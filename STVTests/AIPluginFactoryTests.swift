import XCTest
import UIKit
@testable import STV

final class AIPluginFactoryTests: XCTestCase {

    func testDesensitizeStripsSecretsAndScripts() {
        let html = """
        <html><head><title>示例站</title><script>var k="sk-1234567890abcdefghijklmnopqrstuv";</script></head>
        <body><div class="vod-list"><a href="/vod/123.html">片名一</a><a href="/vod/456.html">片名二</a></div>
        <p>联系 test@example.com 或 13812345678</p></body></html>
        """
        let sample = AIPluginFactory.desensitize(html: html, base: URL(string: "https://example.com/")!)
        XCTAssertFalse(sample.contains("sk-1234567890"))
        XCTAssertFalse(sample.contains("test@example.com"))
        XCTAssertFalse(sample.contains("13812345678"))
        XCTAssertTrue(sample.contains("/vod/{id}.html"))
        XCTAssertTrue(sample.contains("示例站"))
    }

    func testLockTightensPermissions() throws {
        let json = """
        {"schema":1,"id":"BAD ID","name":"x","version":"v1","author":{"name":"a"},"type":"video",
         "adult":true,"minAppVersion":"9.9.9","entry":"evil.js",
         "permissions":{"http":["example.com","evil.com"],"media":["cdn.evil.com"],
                        "cloudflare":true,"storage":true,"login":true},
         "capabilities":["detail","play"],"loginUrl":"https://example.com/login"}
        """
        let m = try PluginManifest.decode(Data(json.utf8))
        let locked = AIPluginFactory.lock(
            m,
            request: .init(targetURL: "https://www.example.com/", name: "示例", type: .novel, adult: false),
            host: "www.example.com")
        XCTAssertEqual(locked.permissions.http, ["*.example.com", "example.com", "www.example.com"].sorted())
        XCTAssertNil(locked.permissions.media)
        XCTAssertEqual(locked.permissions.cloudflare, false)
        XCTAssertEqual(locked.permissions.storage, false)
        XCTAssertEqual(locked.permissions.login, false)
        XCTAssertNil(locked.loginUrl)
        XCTAssertEqual(locked.entry, "main.js")
        XCTAssertEqual(locked.type, .novel)
        XCTAssertEqual(locked.adult, false)
        XCTAssertEqual(locked.id, "com.aifactory.example-com")
        XCTAssertEqual(locked.version, "1.0.0")
        XCTAssertTrue(locked.problems().isEmpty, "\(locked.problems())")
    }

    func testScanRejectsSandboxEscapes() {
        XCTAssertThrowsError(try AIPluginFactory.scan(source: "export default { async home(){ return eval('1') } }"))
        XCTAssertThrowsError(try AIPluginFactory.scan(source: "export default { async home(){ return fetch('/x') } }"))
        XCTAssertThrowsError(try AIPluginFactory.scan(source: "const x = 1"))
        XCTAssertNoThrow(try AIPluginFactory.scan(
            source: "export default { async home(){ const r = await host.http.get('https://example.com/'); return {categories:[],items:[]} } }"))
    }

    func testAvatarFrameAdaptPunchesHoleAndClearsCorners() throws {
        // 一张全不透明的红图（模型没给透明底的最坏情况）
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let red = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 384), format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 384))
        }
        let data = try XCTUnwrap(red.pngData())
        for shape in AvatarShape.allCases {
            let adapted = try XCTUnwrap(AIAvatarFrame.adapt(data: data, shape: shape))
            // 适配产物必须能通过既有自定义框校验（透明 PNG、中心镂空）
            let checked = AvatarImagePipeline.customFrameImage(from: adapted)
            XCTAssertNotNil(checked.image, "\(shape): \(checked.error ?? "")")
            XCTAssertEqual(checked.image?.size.width, 1024)
            XCTAssertEqual(checked.image?.size.height, 1024)
        }
        XCTAssertTrue(AIAvatarFrame.prompt(style: "樱花", shape: .circle).contains("circular"))
        XCTAssertTrue(AIAvatarFrame.prompt(style: "樱花", shape: .rounded).contains("rounded-square"))
    }

    func testSRTParseKeepsTimeAxis() {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,000
        Hello there

        2
        00:00:04,000 --> 00:00:06,000
        General Kenobi
        """
        let blocks = AISuite.parseSRT(srt)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].head, "1\n00:00:01,000 --> 00:00:03,000")
        XCTAssertEqual(blocks[1].body, ["General Kenobi"])
        XCTAssertTrue(AISuite.parseSRT("不是字幕").isEmpty)
    }

    func testParseBundleToleratesFences() throws {
        let reply = """
        ```json
        {"manifest":{"schema":1,"id":"com.example.site","name":"示例","version":"1.0.0",
        "author":{"name":"AI插件工厂"},"type":"video","adult":false,"minAppVersion":"1.0.0",
        "entry":"main.js","permissions":{"http":["example.com"]},"capabilities":["detail","play"]},
        "source":"export default {}"}
        ```
        """
        let (m, source) = try AIPluginFactory.parseBundle(reply)
        XCTAssertEqual(m.id, "com.example.site")
        XCTAssertEqual(source, "export default {}")
    }
}
