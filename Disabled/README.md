# 暂时停用的资源

## JevShare.entitlements

分享扩展的旧 entitlement 模板。当前分享扩展不走 App Group，靠 URL Scheme + 剪贴板把文字交给主 App，因此不需要这个文件。

## 关于 App Group 的更正（2026-12-24）

早期版本以为免费 Personal Team 不能 provision App Groups，因此把键盘扩展停用在这里。实测已证伪：免费 Apple ID 可以签发带 `com.apple.security.application-groups` 的描述文件，键盘扩展已移回 `JevKeyboard/` 并正式启用，主 App 与键盘共用 `group.com.fullyzhang.jevassistant`（见 `project.yml` 的 `JEV_APP_GROUP`）。
