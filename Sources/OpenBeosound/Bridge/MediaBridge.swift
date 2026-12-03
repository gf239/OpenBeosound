import Foundation

/// The LAN-facing listener: the speakers fetch test sounds and speech clips from here and nothing else is exposed.
final class MediaBridge: HTTPHandling {
    func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer? { nil }

    func handle(_ req: HTTPRequest, _ res: HTTPResponse) async {
        guard req.method == "GET" || req.method == "HEAD" else {
            res.error(405, "not allowed")
            return
        }
        guard req.path.hasPrefix("/static/"), let url = MediaKit.fileURL(String(req.path.dropFirst("/static/".count))) else {
            res.error(404, "not found")
            return
        }
        res.file(url, contentType: "audio/wav")
    }
}
