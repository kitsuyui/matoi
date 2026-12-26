import Foundation
import UpdateSources

@main
enum MatoiNetworkChecks {
    static func main() {
        let accepted = ["https://updates.example.com/feed.xml", "https://updates.example.com:443/feed.xml"]
        let rejected = [
            "http://updates.example.com/feed.xml",
            "https://updates.example.com:8443/feed.xml",
            "https://user:password@updates.example.com/feed.xml",
            "https://127.0.0.1/feed.xml",
            "https://[::1]/feed.xml",
            "https://localhost/feed.xml",
            "https://one.localhost/feed.xml",
            "https://printer.local./feed.xml",
            "https://0x7f.0.0.1/feed.xml",
            "https://router.home.arpa/feed.xml",
            "https://printer.local/feed.xml",
            "https://updates/feed.xml",
        ]
        for value in accepted { precondition(MatoiNetworkPolicy.allows(URL(string: value)!), value) }
        for value in rejected { precondition(!MatoiNetworkPolicy.allows(URL(string: value)!), value) }
        precondition(URLSessionFetcher.userAgent == "Matoi")
    }
}
