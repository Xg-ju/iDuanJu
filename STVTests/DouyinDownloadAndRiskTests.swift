import XCTest
@testable import STV

/// 任务 D：写操作失败分类（已登录不误报需要登录）+ 内核下载任务解码。
final class DouyinDownloadAndRiskTests: XCTestCase {

    private func api(_ code: String, _ message: String, action: String? = nil) -> CoreAPIError {
        CoreAPIError(code: code, message: message, action: action, status: 401)
    }

    func testStrongLoginExpiryClassifiedAsExpired() {
        // 上游 dy/write.go：status_code 8 → ErrNeedLogin →
        // core dyErr 文案「抖音说没登录：请重新导入 Cookie…」。
        let error = api("need_login", "抖音说没登录：请重新导入 Cookie，或用电脑端「客厅伴侣」同步登录",
                        action: "login")
        XCTAssertEqual(DouyinRiskPrompt.classify(error), .loginExpired)
        XCTAssertTrue(DouyinRiskPrompt.needsUserAction(error))
        XCTAssertEqual(DouyinRiskPrompt.from(error, actionName: "点赞").kind, .login)
    }

    func testWeakNeedLoginIsUnconfirmedNotExpired() {
        // 内核前置检查文案：本地还登录着时撞到它不等于过期。
        let error = api("need_login", "登录抖音后才能点赞、收藏、关注", action: "login")
        XCTAssertEqual(DouyinRiskPrompt.classify(error), .loginUnconfirmed)
        XCTAssertFalse(DouyinRiskPrompt.needsUserAction(error))
        XCTAssertFalse(DouyinRiskPrompt.noticeText(error, actionName: "点赞").contains("需要登录"))
    }

    func testSignatureMaterialMissingIsNotLogin() {
        let error = api("upstream", "抖音页面里没有签名素材，可能没登录", action: "retry")
        XCTAssertEqual(DouyinRiskPrompt.classify(error), .signature)
    }

    func testFollow403RefusalIsNotLogin() {
        let error = api("upstream", "抖音拒绝了关注操作（HTTP 403），请在抖音网页确认登录和验证状态后重试",
                        action: "retry")
        XCTAssertEqual(DouyinRiskPrompt.classify(error), .signature)
    }

    func testVerifyAndNetworkAndOther() {
        XCTAssertEqual(DouyinRiskPrompt.classify(
            api("need_verify", "抖音要求先完成验证", action: "companion")), .verify)
        XCTAssertEqual(DouyinRiskPrompt.classify(
            api("timeout", "请求超时", action: "retry")), .network)
        XCTAssertEqual(DouyinRiskPrompt.classify(URLError(.notConnectedToInternet)), .network)
        XCTAssertEqual(DouyinRiskPrompt.classify(
            api("upstream", "抖音没接受（HTTP 500）", action: "retry")), .other)
    }

    func testDownloadItemDecodesUpstreamShape() throws {
        let json = """
        {"jobId":"dl-abc","source":"douyin","id":"123","title":"标题","author":"作者",
         "cover":"https://example.com/c.jpg","episodeIndex":0,"mediaType":"video",
         "streamType":"progressive","status":"downloading","progress":0.5,
         "bytesDone":1048576,"bytesTotal":2097152,"filePath":"","fileUrl":"",
         "error":"","createdAt":"2026-12-24T00:00:00Z","updatedAt":"2026-12-24T00:00:01Z"}
        """
        let item = try JSONDecoder().decode(CoreDownloadItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.phase, .active)
        XCTAssertEqual(item.sourceLabel, "抖音")
        XCTAssertTrue(item.statusText.contains("50%"))
        XCTAssertNil(item.localFileURL)
    }

    func testDownloadPhaseAndFailureText() throws {
        let failed = try JSONDecoder().decode(CoreDownloadItem.self, from: Data(
            #"{"jobId":"dl-x","source":"bili","id":"BV1","title":"t","status":"failed","error":"网络中断"}"#.utf8))
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertTrue(failed.statusText.contains("网络中断"))

        let unknown = try JSONDecoder().decode(CoreDownloadItem.self, from: Data(
            #"{"jobId":"dl-y","status":"mystery"}"#.utf8))
        XCTAssertEqual(unknown.phase, .failed)
    }
}

