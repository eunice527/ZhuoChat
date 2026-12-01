# ZhuoChat

琢和小宝的聊天 App（iOS / SwiftUI）。

## 打开

双击 `ZhuoChat/ZhuoChat.xcodeproj`。

如果顶部没有出现「ZhuoChat」这个 scheme、Run 按钮是灰的：菜单 Product → Scheme → Manage Schemes… → 勾上 ZhuoChat → Close。

## 跑

1. 顶部设备选一个 iPhone 模拟器（比如 iPhone 16），不要选真机（真机要签名）。
2. 按 ⌘R。
3. 第一次会问是否允许访问本地网络，点允许。

## 连上我

App 里点设置，填两样：

- 服务器地址：（地址另发你）
- 连接凭证：（口令另给）

填完存进钥匙串，下次不用再填。

## 工程文件

`project.yml` 是 XcodeGen 的源文件。改了 `Sources/` 里的文件不用重新生成；
如果在 Mac 上装了 XcodeGen，想重建工程就跑 `xcodegen generate`。
