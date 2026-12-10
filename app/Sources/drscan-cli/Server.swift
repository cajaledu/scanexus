import Foundation
import Network
import ScanCore

/// Minimal LAN-only HTTP server so an iPad/iPhone/other computer can scan through this Mac.
/// - HTTP Basic auth (user "scan", password from DRSCAN_PASSWORD or Keychain item "drscan-lan").
/// - Rejects clients that are not loopback / RFC1918 / link-local / ULA addresses.
/// - Opens the scanner only for the duration of a scan, so the Mac app can use it too.
/// - Plain HTTP: the password and the scans travel unencrypted, so it is for a network you trust (your own home
///   or office network), never a public one.
/// Nothing a client sends is trusted: the request head is parsed strictly (`HTTPRequestHead`), the password is
/// checked before the body is read, and file names are never put into HTML or headers as they come.
final class ScanServer: @unchecked Sendable {
    let port: UInt16
    let outDir: URL
    let password: String
    let queue = DispatchQueue(label: "drscan.http")
    let scanLock = NSLock()
    var busy = false

    init(port: UInt16, outDir: URL, password: String) {
        self.port = port; self.outDir = outDir; self.password = password
    }

    func run() throws -> Never {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
        log("Scanexus LAN server on port \(port), saving to \(outDir.path). Open http://<this-mac>.local:\(port)/ on the iPad.")
        log("Plain HTTP (no encryption): use it only on a network you trust.")
        PageProcessor.warmUp()
        dispatchMain()
    }

    static func isPrivate(_ ep: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = ep else { return false }
        switch host {
        case .ipv4(let a):
            let b = [UInt8](a.rawValue)
            return b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
        case .ipv6(let a):
            let b = [UInt8](a.rawValue)
            if a == .loopback { return true }
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }      // link-local
            if (b[0] & 0xfe) == 0xfc { return true }                        // ULA
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { // v4-mapped
                return b[12] == 10 || b[12] == 127 || (b[12] == 172 && (16...31).contains(b[13])) || (b[12] == 192 && b[13] == 168)
            }
            return false
        default: return false
        }
    }

    func accept(_ c: NWConnection) {
        guard Self.isPrivate(c.endpoint) else { c.cancel(); return }
        c.start(queue: queue)
        // A client that connects and never sends a complete request is dropped.
        let idle = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + 20, execute: idle)
        receive(c, buffer: Data(), idle: idle)
    }

    func receive(_ c: NWConnection, buffer: Data, idle: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head: HTTPRequestHead
                do { head = try HTTPRequestHead(String(decoding: buf[..<r.lowerBound], as: UTF8.self)) } catch {
                    idle.cancel()
                    let tooLarge = (error as? HTTPRequestHead.ParseError) == .tooLarge
                    self.send(c, tooLarge ? "413 Content Too Large" : "400 Bad Request", "text/plain", Data("bad request".utf8))
                    return
                }
                // The password comes first: nothing else of the request is looked at without it.
                guard head.isAuthorized(user: "scan", password: self.password) else {
                    idle.cancel()
                    let deny = { self.send(c, "401 Unauthorized", "text/plain", Data("Login required".utf8), extra: "WWW-Authenticate: Basic realm=\"Scanexus\"\r\n") }
                    // A wrong password is answered slowly, so guessing takes long.
                    if head.basicCredentials != nil { self.queue.asyncAfter(deadline: .now() + 1, execute: deny) } else { deny() }
                    return
                }
                let body = buf[r.upperBound...]
                if body.count >= head.contentLength {
                    idle.cancel()
                    self.handle(c, head: head, body: Data(body.prefix(head.contentLength)))
                    return
                }
            }
            if done || err != nil || buf.count > HTTPRequestHead.maxBody + 65536 { idle.cancel(); c.cancel(); return }
            self.receive(c, buffer: buf, idle: idle)
        }
    }

    func send(_ c: NWConnection, _ status: String, _ type: String, _ body: Data, extra: String = "") {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
            + "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\(extra)\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }

    func json(_ c: NWConnection, _ obj: Any, status: String = "200 OK") {
        send(c, status, "application/json", (try? JSONSerialization.data(withJSONObject: obj)) ?? Data())
    }

    func handle(_ c: NWConnection, head: HTTPRequestHead, body: Data) {
        switch (head.method, head.path) {
        case ("GET", "/"):
            // The page only talks to this server and cannot be framed by another site.
            send(c, "200 OK", "text/html; charset=utf-8", Data(webPage.utf8),
                 extra: "Content-Security-Policy: default-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'\r\n")
        case ("GET", "/api/scans"):
            let files = ((try? FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "pdf" && HTTPRequestHead.isSafeFileName($0.lastPathComponent) }
                .sorted { (a, b) in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da > db
                }.prefix(20).map(\.lastPathComponent)
            scanLock.lock(); let isBusy = busy; scanLock.unlock()
            json(c, ["files": Array(files), "busy": isBusy])
        case ("POST", "/api/scan"):
            // JSON only: a form on another web site cannot send it (the browser asks first, and gets no permission).
            guard head.isJSON else { send(c, "415 Unsupported Media Type", "text/plain", Data("send JSON".utf8)); return }
            let opts = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            DispatchQueue.global(qos: .userInitiated).async { self.scan(c, opts) }
        case ("GET", _) where head.path.hasPrefix("/files/"):
            let name = String(head.path.dropFirst("/files/".count))
            guard HTTPRequestHead.isSafeFileName(name), name.lowercased().hasSuffix(".pdf"),
                  let data = try? Data(contentsOf: outDir.appendingPathComponent(name)) else {
                send(c, "404 Not Found", "text/plain", Data("not found".utf8)); return
            }
            send(c, "200 OK", "application/pdf", data, extra: "Content-Disposition: \(HTTPRequestHead.contentDisposition(inline: name))\r\n")
        default:
            send(c, "404 Not Found", "text/plain", Data("not found".utf8))
        }
    }

    func scan(_ c: NWConnection, _ o: [String: Any]) {
        scanLock.lock()
        if busy { scanLock.unlock(); json(c, ["error": "A scan is already running."], status: "409 Conflict"); return }
        busy = true; scanLock.unlock()
        defer { scanLock.lock(); busy = false; scanLock.unlock() }

        var s = ScanSettings()
        s.duplex = o["duplex"] as? Bool ?? true
        s.mode = ColorMode(rawValue: o["mode"] as? String ?? "Gray") ?? .gray
        s.dpi = min(max(o["dpi"] as? Int ?? 300, 75), 1200)
        s.ocr = o["ocr"] as? Bool ?? true
        s.skipBlankPages = o["skipBlank"] as? Bool ?? true
        let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Scan {date} {time}"
        let t0 = Date()
        var frames: [ScanFrame] = []
        var scanError: String?
        do {
            let ses = try ScanSession.open()
            defer { ses.close() }
            try ses.scanBatch(s) { frames.append($0) }
        } catch {
            scanError = error.localizedDescription
        }
        guard !frames.isEmpty else { json(c, ["error": scanError ?? "No pages scanned."], status: "500 Internal Server Error"); return }
        let pages = frames.map { PageProcessor.process($0, settings: s) }.filter { !(s.skipBlankPages && $0.isBlank) }
        guard !pages.isEmpty else { json(c, ["error": "All pages were blank."], status: "500 Internal Server Error"); return }
        let base = PDFWriter.filename(template: name)
        let url = PDFWriter.uniqueURL(dir: outDir, base: base)
        do { try PDFWriter.write(pages, to: url, title: base) } catch {
            json(c, ["error": "Could not write PDF: \(error.localizedDescription)"], status: "500 Internal Server Error"); return
        }
        log("scanned \(frames.count) sides -> \(url.lastPathComponent) (\(pages.count) pages) in \(Int(Date().timeIntervalSince(t0)))s")
        var r: [String: Any] = ["file": url.lastPathComponent, "pages": pages.count, "sides": frames.count,
                                "seconds": Int(Date().timeIntervalSince(t0))]
        if let scanError { r["warning"] = scanError }
        json(c, r)
    }
}

let webPage = """
<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Scanexus</title>
<style>
:root{--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--mut:#6e6e73;--acc:#0071e3;--line:#d2d2d7}
@media (prefers-color-scheme:dark){:root{--bg:#000;--card:#1c1c1e;--fg:#f5f5f7;--mut:#98989d;--acc:#0a84ff;--line:#38383a}}
*{box-sizing:border-box}body{margin:0;font:17px -apple-system,system-ui,sans-serif;background:var(--bg);color:var(--fg)}
main{max-width:640px;margin:0 auto;padding:24px 16px}h1{font-size:28px;margin:0 0 16px}
.card{background:var(--card);border-radius:14px;padding:4px 16px;margin-bottom:16px}
.row{display:flex;justify-content:space-between;align-items:center;padding:12px 0;border-bottom:1px solid var(--line)}.row:last-child{border:0}
select,input[type=text]{font:inherit;color:inherit;background:transparent;border:0;text-align:right;max-width:60%}
button{width:100%;font:600 19px -apple-system,system-ui;padding:16px;border:0;border-radius:14px;background:var(--acc);color:#fff}
button:disabled{opacity:.5}#msg{color:var(--mut);margin:14px 4px;min-height:1.4em}a{color:var(--acc);text-decoration:none}
li{padding:10px 0;border-bottom:1px solid var(--line);list-style:none}ul{padding:0;margin:0}
</style></head><body><main>
<h1>Scanexus</h1>
<div class="card">
<div class="row"><span>Sides</span><select id="duplex"><option value="1">Double-sided</option><option value="0">Single-sided</option></select></div>
<div class="row"><span>Color</span><select id="mode"><option value="Gray">Grayscale</option><option value="Color">Color</option><option value="Lineart">Black &amp; White</option></select></div>
<div class="row"><span>Resolution</span><select id="dpi"><option>200</option><option selected>300</option><option>400</option><option>600</option></select></div>
<div class="row"><span>Searchable (OCR)</span><input type="checkbox" id="ocr" checked></div>
<div class="row"><span>Skip blank pages</span><input type="checkbox" id="skip" checked></div>
<div class="row"><span>Name</span><input type="text" id="name" value="Scan {date} {time}"></div>
</div>
<button id="go">Scan</button><div id="msg"></div>
<div class="card"><ul id="list"></ul></div>
</main><script>
const $=id=>document.getElementById(id);
// File names and messages are shown as text, never as HTML.
function link(f){const a=document.createElement('a');a.href='/files/'+encodeURIComponent(f);a.target='_blank';a.textContent=f;return a}
function item(x){const li=document.createElement('li');li.append(x);return li}
async function list(){try{const r=await fetch('/api/scans');const j=await r.json();
$('list').replaceChildren(...(j.files.length?j.files.map(f=>item(link(f))):[item('No scans yet')]));}catch(e){}}
$('go').onclick=async()=>{$('go').disabled=true;$('msg').textContent='Scanning… keep the pages in the feeder.';
try{const r=await fetch('/api/scan',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({
duplex:$('duplex').value==='1',mode:$('mode').value,dpi:+$('dpi').value,ocr:$('ocr').checked,skipBlank:$('skip').checked,name:$('name').value})});
const j=await r.json();const m=$('msg');m.replaceChildren();
if(j.error){m.textContent='⚠️ '+j.error}else{m.append('Saved ',link(j.file),` · ${j.pages} pages · ${j.seconds}s`);
if(j.warning){m.append(document.createElement('br'),'⚠️ '+j.warning)}}}
catch(e){$('msg').textContent='⚠️ '+e}
$('go').disabled=false;list();};
list();
</script></body></html>
"""
