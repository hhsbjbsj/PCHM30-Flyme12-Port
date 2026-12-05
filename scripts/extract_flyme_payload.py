#!/usr/bin/env python3
"""Stream-extract selected partitions from Meizu Flyme OTA update.zip (payload.bin) over HTTPS Range requests."""
import concurrent.futures
import http.client
import lzma
import os
import ssl
import struct
import sys
import time
import urllib.parse
import urllib.request
import zlib
from pathlib import Path

try:
    import bz2
except ImportError:
    bz2 = None


def resolve_flyme_url(url_or_key: str) -> str:
    if url_or_key.startswith("http") and "firmware-res.flyme.com" in url_or_key:
        return url_or_key
    url = url_or_key if url_or_key.startswith("http") else f"https://www.flyme.cn/zh/download?key={url_or_key}"
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None

    op = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx), urllib.request.ProxyHandler({}), NoRedirect)
    req = urllib.request.Request(url, headers={
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
        "Referer": "https://www.flyme.cn/firmwarelist-200.html",
    })
    try:
        r = op.open(req, timeout=20)
        return r.geturl()
    except urllib.error.HTTPError as e:
        loc = e.headers.get("Location")
        if loc:
            return loc
        raise


class HttpsRangeFetcher:
    def __init__(self, url: str, concurrency: int = 12):
        self.url = resolve_flyme_url(url)
        self.parsed = urllib.parse.urlparse(self.url)
        self.host = self.parsed.hostname
        self.port = self.parsed.port or (443 if self.parsed.scheme == "https" else 80)
        self.path = self.parsed.path + (("?" + self.parsed.query) if self.parsed.query else "")
        self.is_https = self.parsed.scheme == "https"
        self.concurrency = concurrency
        self.ctx = ssl.create_default_context()
        self.ctx.check_hostname = False
        self.ctx.verify_mode = ssl.CERT_NONE
        self.size = self._probe_size()

    def _connect(self):
        if self.is_https:
            return http.client.HTTPSConnection(self.host, self.port, timeout=30, context=self.ctx)
        return http.client.HTTPConnection(self.host, self.port, timeout=30)

    def _probe_size(self) -> int:
        conn = self._connect()
        try:
            conn.request("GET", self.path, headers={
                "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
                "Referer": "https://www.flyme.cn/",
                "Range": "bytes=0-1",
            })
            resp = conn.getresponse()
            resp.read()
            cr = resp.getheader("Content-Range", "")
            if "/" in cr:
                return int(cr.split("/")[-1])
            raise RuntimeError(f"Range probe failed: HTTP {resp.status} CR={cr!r}")
        finally:
            conn.close()

    def fetch_range(self, start: int, end: int) -> bytes:
        expected = end - start + 1
        last_err = None
        for attempt in range(10):
            conn = None
            try:
                conn = self._connect()
                conn.request("GET", self.path, headers={
                    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
                    "Referer": "https://www.flyme.cn/",
                    "Range": f"bytes={start}-{end}",
                })
                resp = conn.getresponse()
                data = resp.read()
                if resp.status in (200, 206) and len(data) == expected:
                    return data
                last_err = RuntimeError(f"HTTP {resp.status}, got {len(data)} != {expected}")
                if resp.status == 429:
                    time.sleep(2.0 * (attempt + 1))
            except Exception as e:
                last_err = e
            finally:
                if conn:
                    try: conn.close()
                    except Exception: pass
            time.sleep(0.6 * (attempt + 1))
        raise RuntimeError(f"fetch_range({start}-{end}) failed: {last_err}")


def read_varint(buf, pos):
    res = 0
    shift = 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80):
            return res, pos
        shift += 7


def iter_proto(buf):
    pos = 0
    n = len(buf)
    while pos < n:
        tag, pos = read_varint(buf, pos)
        fn = tag >> 3
        wt = tag & 7
        if wt == 0:
            val, pos = read_varint(buf, pos)
            yield fn, wt, val
        elif wt == 2:
            ln, pos = read_varint(buf, pos)
            val = buf[pos:pos + ln]
            pos += ln
            yield fn, wt, val
        elif wt == 1:
            pos += 8
        elif wt == 5:
            pos += 4
        else:
            raise ValueError(f"Unsupported wire type {wt}")


def find_payload_offset(fetcher: HttpsRangeFetcher) -> int:
    head = fetcher.fetch_range(0, 16383)
    pos = 0
    while pos + 30 <= len(head):
        if head[pos:pos + 4] != b"PK\x03\x04":
            break
        _, _, _, _, _, _, _, csz, _, fnlen, exlen = struct.unpack_from("<IHHHHHIIIHH", head, pos)
        fname = head[pos + 30:pos + 30 + fnlen].decode("utf-8", "replace")
        data_off = pos + 30 + fnlen + exlen
        if fname == "payload.bin":
            return data_off
        pos = data_off + csz
    raise RuntimeError("payload.bin not found in ZIP header")


def parse_manifest(fetcher: HttpsRangeFetcher, payload_offset: int):
    hdr = fetcher.fetch_range(payload_offset, payload_offset + 23)
    assert hdr[:4] == b"CrAU", f"Bad payload magic: {hdr[:4]!r}"
    ver, mlen, mslen = struct.unpack(">QQI", hdr[4:24])
    assert ver == 2, f"Unsupported payload version {ver}"
    mbytes = fetcher.fetch_range(payload_offset + 24, payload_offset + 24 + mlen - 1)
    data_blob_start = payload_offset + 24 + mlen + mslen

    block_size = 4096
    partitions = {}
    for fn, wt, val in iter_proto(mbytes):
        if fn == 3 and wt == 0:
            block_size = val
        elif fn == 13 and wt == 2:
            pname = ""
            ops = []
            new_size = 0
            for pfn, pwt, pval in iter_proto(val):
                if pfn == 1 and pwt == 2:
                    pname = pval.decode("utf-8")
                elif pfn == 7 and pwt == 2:
                    for ifn, iwt, ival in iter_proto(pval):
                        if ifn == 1 and iwt == 0:
                            new_size = ival
                elif pfn == 8 and pwt == 2:
                    otype = 0; doff = 0; dlen = 0; exts = []
                    for ofn, owt, oval in iter_proto(pval):
                        if ofn == 1 and owt == 0: otype = oval
                        elif ofn == 2 and owt == 0: doff = oval
                        elif ofn == 3 and owt == 0: dlen = oval
                        elif ofn == 6 and owt == 2:
                            sb = 0; nb = 0
                            for efn, ewt, eval_ in iter_proto(oval):
                                if efn == 1 and ewt == 0: sb = eval_
                                elif efn == 2 and ewt == 0: nb = eval_
                            exts.append((sb, nb))
                    ops.append((otype, doff, dlen, exts))
            partitions[pname] = (new_size, ops)
    return block_size, data_blob_start, partitions


def extract_partition(fetcher: HttpsRangeFetcher, block_size: int, blob_start: int, pname: str, pinfo, out_dir: str):
    new_sz, ops = pinfo
    out_path = Path(out_dir) / f"{pname}.img"
    print(f"[EXTRACT] {pname}: {new_sz/1024/1024:.1f} MiB, {len(ops)} ops -> {out_path}", flush=True)
    out_f = open(out_path, "wb")
    out_f.truncate(new_sz)

    # Group contiguous non-zero ops into ~8 MiB HTTP range batches for 40-60 MiB/s speed!
    data_ops = [op for op in ops if op[0] != 6 and op[2] > 0]
    total_dl = sum(op[2] for op in data_ops)
    batches = []
    cur = []
    cur_start = None
    cur_end = None
    for op in data_ops:
        s = blob_start + op[1]
        e = s + op[2] - 1
        if cur and (s == cur_end + 1) and ((e - cur_start + 1) <= 8 * 1024 * 1024):
            cur.append(op)
            cur_end = e
        else:
            if cur:
                batches.append((cur_start, cur_end, cur))
            cur = [op]
            cur_start = s
            cur_end = e
    if cur:
        batches.append((cur_start, cur_end, cur))

    t0 = time.time()
    done_dl = 0
    last_pct = -1

    def fetch_batch(b):
        bs, be, bops = b
        raw = fetcher.fetch_range(bs, be)
        results = []
        for otype, doff, dlen, exts in bops:
            rel = (blob_start + doff) - bs
            chunk = raw[rel:rel + dlen]
            if otype == 0:
                dec = chunk
            elif otype == 1:
                dec = bz2.decompress(chunk)
            elif otype == 8:
                dec = lzma.decompress(chunk)
            elif otype == 14:
                import zstandard as zstd
                dec = zstd.ZstdDecompressor().decompress(chunk)
            else:
                raise RuntimeError(f"Unsupported op type {otype}")
            results.append((dec, exts))
        return dlen_sum(bops), results

    def dlen_sum(bops):
        return sum(x[2] for x in bops)

    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=fetcher.concurrency) as ex:
            futs = [ex.submit(fetch_batch, b) for b in batches]
            for fut in concurrent.futures.as_completed(futs):
                dl_b, results = fut.result()
                for dec, exts in results:
                    pos = 0
                    for sb, nb in exts:
                        ln = nb * block_size
                        out_f.seek(sb * block_size)
                        out_f.write(dec[pos:pos + ln])
                        pos += ln
                done_dl += dl_b
                if total_dl > 0:
                    pct = int(done_dl * 100 / total_dl)
                    if pct >= last_pct + 10 or done_dl == total_dl:
                        last_pct = pct
                        el = max(0.1, time.time() - t0)
                        print(f"  [{pname}] {done_dl*100/total_dl:5.1f}% ({done_dl/1024/1024:.1f}/{total_dl/1024/1024:.1f} MiB, {done_dl/1024/1024/el:.1f} MiB/s)", flush=True)
    finally:
        out_f.close()
    print(f"[DONE] {pname}.img ({new_sz/1024/1024:.1f} MiB) in {time.time()-t0:.1f}s", flush=True)


def main():
    if len(sys.argv) < 4:
        print("Usage: extract_flyme_payload.py <flyme_key_or_url> <out_dir> <part1> [part2 ...]", file=sys.stderr)
        sys.exit(1)
    url_or_key = sys.argv[1]
    out_dir = sys.argv[2]
    wanted = sys.argv[3:]
    Path(out_dir).mkdir(parents=True, exist_ok=True)
    fetcher = HttpsRangeFetcher(url_or_key, concurrency=4)
    p_start = find_payload_offset(fetcher)
    bs, blob_start, partitions = parse_manifest(fetcher, p_start)
    print(f"[INFO] payload_offset={p_start}, block_size={bs}, partitions={len(partitions)}", flush=True)
    for w in wanted:
        if w not in partitions:
            print(f"[WARN] Partition '{w}' not in payload, skipping", flush=True)
            continue
        extract_partition(fetcher, bs, blob_start, w, partitions[w], out_dir)


if __name__ == "__main__":
    main()
