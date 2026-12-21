import Foundation
import XCTest
import SwiftUI

#if targetEnvironment(simulator)
enum Link {
    static func phase(_ update: String? = nil) async throws -> String {
        var request = URLRequest(url:URL(string:"http://127.0.0.1:18887/pair")!,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:4)
        if let update {
            request.httpMethod = "POST"
            request.httpBody = Data(update.utf8)
        }
        let (data,_) = try await URLSession.shared.data(for:request)
        return try JSONDecoder().decode(String.self, from:data)
    }

    @MainActor static func wait(_ message: String, timeout: Double = 25, until test: () async throws -> Bool) async throws {
        let start = ContinuousClock.now
        repeat {
            if try await test() { return }
            try await Task.sleep(for:.milliseconds(200))
        } while start.duration(to:.now) < .seconds(timeout)
        throw NSError(domain:"FoyerLab",code:1,userInfo:[NSLocalizedDescriptionKey: "Timed out on " + message])
    }

    @MainActor static func record(_ window: UIWindow, as name: String, in test: XCTestCase) {
        window.layoutIfNeeded()
        let picture = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in
            window.drawHierarchy(in:window.bounds, afterScreenUpdates:true)
        }
        let a = XCTAttachment(image:picture,quality:.original)
        a.name = name
        a.lifetime = .keepAlways
        test.add(a)
    }
}
#endif
