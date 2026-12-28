"""A small stand-in for S3, only for the tests: keeps everything in memory and listens on this Mac only.
Usage: fake-s3.py [FAIL_AFTER_PARTS]. Prints its port. `GET /-/log` answers with the requests so far."""
import hashlib, re, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape
import xml.etree.ElementTree as ET

buckets, uploads, log, lock = {"photos": {}, "other": {}}, {}, [], threading.Lock()
parts_left = int(sys.argv[1]) if len(sys.argv) > 1 else None


def stamp(when, header=False):
    return time.strftime("%a, %d %b %Y %H:%M:%S GMT" if header else "%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(when))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_): pass

    def answer(self, status, body=b"", **headers):
        if isinstance(body, str): body = ('<?xml version="1.0" encoding="UTF-8"?>' + body).encode()
        self.send_response(status)
        for name, value in headers.items(): self.send_header(name.replace("_", "-"), value)
        if "Content_Length" not in headers: self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)

    def fail(self, status, code): self.answer(status, f"<Error><Code>{code}</Code><Message>{code} here</Message></Error>")

    def handle_one(self):
        global parts_left
        url = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(url.query, keep_blank_values=True))
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if url.path == "/-/log": return self.answer(200, "\n".join(log).encode())
        path = urllib.parse.unquote(url.path)
        with lock:
            log.append(f"{self.command} {path} {' '.join(sorted(query))}".strip())
            if "Credential=wrong" in self.headers.get("Authorization", ""): return self.fail(403, "InvalidAccessKeyId")
            _, bucket, *rest = path.split("/", 2)
            key = rest[0] if rest else ""
            if not bucket:
                return self.answer(200, "<ListAllMyBucketsResult><Buckets>" + "".join(f"<Bucket><Name>{b}</Name><CreationDate>{stamp(0)}</CreationDate></Bucket>" for b in buckets) + "</Buckets></ListAllMyBucketsResult>")
            if bucket not in buckets: return self.fail(404, "NoSuchBucket")
            objects = buckets[bucket]
            if not key: return self.bucket(objects, query, body)
            old, now = objects.get(key), time.time()
            if self.command == "PUT" and "partNumber" in query:
                if query["uploadId"] not in uploads: return self.fail(404, "NoSuchUpload")
                if parts_left is not None:
                    if parts_left == 0: return self.close_now()
                    parts_left -= 1
                tag = f'"{hashlib.md5(body).hexdigest()}"'
                uploads[query["uploadId"]][int(query["partNumber"])] = (body, tag)
                return self.answer(200, ETag=tag)
            if self.command == "GET" and "uploadId" in query:
                if query["uploadId"] not in uploads: return self.fail(404, "NoSuchUpload")
                return self.answer(200, "<ListPartsResult><IsTruncated>false</IsTruncated>" + "".join(f"<Part><PartNumber>{n}</PartNumber><ETag>{escape(t)}</ETag><Size>{len(b)}</Size></Part>" for n, (b, t) in sorted(uploads[query["uploadId"]].items())) + "</ListPartsResult>")
            if self.command == "DELETE" and "uploadId" in query:
                return self.answer(204) if uploads.pop(query["uploadId"], None) is not None else self.fail(404, "NoSuchUpload")
            if self.command == "POST" and "uploads" in query:
                name = f"up{len(log)}"
                uploads[name] = {}
                return self.answer(200, f"<InitiateMultipartUploadResult><UploadId>{name}</UploadId></InitiateMultipartUploadResult>")
            if self.command in ("PUT", "POST"):
                if self.headers.get("If-None-Match") == "*" and old: return self.fail(412, "PreconditionFailed")
                source, result = self.headers.get("x-amz-copy-source"), ""
                if "uploadId" in query:
                    have = uploads.get(query["uploadId"])
                    if have is None: return self.fail(404, "NoSuchUpload")
                    wanted = self.wanted(body)
                    if any(n not in have or have[n][1].strip('"') != t for n, t in wanted): return self.fail(400, "InvalidPart")
                    if any(len(have[n][0]) < 5 * 1024 * 1024 for n, _ in wanted[:-1]): return self.fail(400, "EntityTooSmall")
                    body, result = b"".join(have[n][0] for n, _ in wanted), "<CompleteMultipartUploadResult/>"
                    del uploads[query["uploadId"]]
                elif source:
                    from_bucket, from_key = urllib.parse.unquote(source).lstrip("/").split("/", 1)
                    if from_key not in buckets[from_bucket]: return self.fail(404, "NoSuchKey")
                    body, result = buckets[from_bucket][from_key][0], "<CopyObjectResult/>"
                tag = f'"{hashlib.md5(body).hexdigest()}"'
                objects[key] = (body, tag, now, self.headers.get("Content-Type", ""))
                return self.answer(200, result, ETag=tag) if result else self.answer(200, ETag=tag)
            if self.command == "DELETE":
                objects.pop(key, None)
                return self.answer(204)
            if not old: return self.fail(404, "NoSuchKey")
            data, tag, when, kind = old
            headers = dict(ETag=tag, Last_Modified=stamp(when, True), Content_Type=kind)
            if self.headers.get("If-Match") not in (None, tag): return self.fail(412, "PreconditionFailed")
            if self.command == "HEAD": return self.answer(200, Content_Length=str(len(data)), **headers)
            span = re.match(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
            if not span: return self.answer(200, data, **headers)
            first, last = int(span[1]), min(int(span[2]), len(data) - 1)
            if first >= len(data): return self.fail(416, "InvalidRange")
            return self.answer(206, data[first:last + 1], Content_Range=f"bytes {first}-{last}/{len(data)}", **headers)

    def wanted(self, body):
        return [(int(p.find("{*}PartNumber").text), p.find("{*}ETag").text.strip('"')) for p in ET.fromstring(body).findall("{*}Part")]

    def close_now(self):
        self.close_connection = True
        self.connection.close()

    def bucket(self, objects, query, body):
        if self.command == "POST" and "delete" in query:
            for item in ET.fromstring(body).iter():
                if item.tag.endswith("Key"): objects.pop(item.text, None)
            return self.answer(200, "<DeleteResult/>")
        prefix, delimiter, after, most = query.get("prefix", ""), query.get("delimiter"), query.get("continuation-token", ""), min(3, int(query.get("max-keys", 1000)))
        rows, common, last = [], [], ""
        for key in sorted(k for k in objects if k.startswith(prefix)):
            row, is_folder = key, delimiter and delimiter in key[len(prefix):]
            if is_folder: row = prefix + key[len(prefix):].split(delimiter)[0] + delimiter
            if row <= after or row in common: continue
            if len(rows) + len(common) == most: break
            common.append(row) if is_folder else rows.append(key)
            last = row
        else: last = ""
        quote = urllib.parse.quote if query.get("encoding-type") == "url" else escape
        return self.answer(200, f"<ListBucketResult><EncodingType>{query.get('encoding-type', '')}</EncodingType><IsTruncated>{'true' if last else 'false'}</IsTruncated>" + (f"<NextContinuationToken>{escape(last)}</NextContinuationToken>" if last else "")
            + "".join(f"<Contents><Key>{quote(k)}</Key><LastModified>{stamp(objects[k][2])}</LastModified><Size>{len(objects[k][0])}</Size></Contents>" for k in rows)
            + "".join(f"<CommonPrefixes><Prefix>{quote(p)}</Prefix></CommonPrefixes>" for p in common) + "</ListBucketResult>")

    do_GET = do_PUT = do_POST = do_DELETE = do_HEAD = handle_one


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=lambda: (sys.stdin.read(), server.shutdown()), daemon=True).start()
print(server.server_port, flush=True)
server.serve_forever()
