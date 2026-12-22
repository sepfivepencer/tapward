import Foundation

/// Marks actions that may not be undoable: sending, deleting, paying, force-pushing...
/// The on-screen words come from the Freefall prototype's Guardian rules.
public enum Risk {
    private static let guiWords = try! NSRegularExpression(
        pattern: #"\b(send(s|ing)?|sent|reply all|delet(e|es|ed|ing)|remov(e|es|ed|ing)|eras(e|es|ed|ing)|trash(es|ed)?|empty trash|discard(s|ed)?|purchas(e|es|ed|ing)|buy(s|ing)?|bought|pay(s|ing)?|paid|place order|check ?out|submit(s|ted|ting)?|publish(es|ed|ing)?|transfer(s|red|ring)?|withdraw(s|n|ing)?|sign(s|ed)? out|log(s|ged)? out|uninstall(s|ed|ing)?|unsubscrib(e|es|ed|ing)|forward(s|ed|ing)?|tweet(s|ed)?|donat(e|es|ed|ing)|move to (bin|trash))\b"#,
        options: [.caseInsensitive])
    private static let guiCJK = ["傳送", "发送", "發送", "删除", "刪除", "購買", "购买", "付款", "支付", "提交", "发布", "發布",
                                 "確認", "确认", "送出", "下單", "下单", "转账", "轉帳", "清空", "退出登录", "卸载"]

    /// Substring → what it means. Checked in order, so the specific ones come first.
    private static let commandPatterns: [(String, String)] = [
        ("rm -rf", "强制删除文件"), ("rm -fr", "强制删除文件"), ("rm -r ", "递归删除文件"),
        ("git push --force", "强制推送"), ("git push -f", "强制推送"), ("git push", "推送代码"),
        ("reset --hard", "丢弃改动"), ("git clean -", "清除未跟踪的文件"), ("sudo ", "用管理员权限"),
        ("| sh", "下载后直接执行"), ("| bash", "下载后直接执行"), ("| zsh", "下载后直接执行"),
        ("drop table", "删除数据表"), ("drop database", "删除数据库"), ("delete from", "删除数据"),
        ("kubectl delete", "删除集群资源"), ("terraform destroy", "销毁基础设施"),
        ("npm publish", "发布软件包"), ("gh pr merge", "合并 PR"), ("gh release create", "发布版本"),
        ("gh repo delete", "删除仓库"), ("mkfs", "格式化磁盘"), ("dd if=", "直接写磁盘"),
        ("diskutil erase", "抹掉磁盘"), ("chmod -r 777", "放开所有权限"),
        ("security find-generic-password", "读取钥匙串"), ("security find-internet-password", "读取钥匙串"),
    ]

    /// Files that hold credentials (RawTrail's credential guard watches the same kind of file).
    private static let credentialPaths = ["/.ssh/", ".aws/credentials", "/.gnupg/", ".netrc", "/.config/gh/hosts",
                                          "/.env", "id_rsa", "id_ed25519", "/Keychains/", ".kube/config",
                                          ".docker/config.json"]

    /// For button titles, menu items and the words an agent attaches to a GUI action.
    public static func gui(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        if let m = guiWords.firstMatch(in: text, range: range), let r = Range(m.range, in: text) {
            return "可能无法撤回：\(text[r].lowercased())"
        }
        if let w = guiCJK.first(where: text.contains) {
            return "可能无法撤回：\(w)"
        }
        return nil
    }

    /// For shell commands.
    public static func command(_ text: String) -> String? {
        let lower = text.lowercased()
        if let hit = commandPatterns.first(where: { lower.contains($0.0) }) {
            return hit.1
        }
        return path(text)
    }

    /// For file paths an agent reads or writes.
    public static func path(_ p: String) -> String? {
        credentialPaths.first(where: { p.contains($0) }).map { "碰到凭据文件（\($0)）" }
    }
}
