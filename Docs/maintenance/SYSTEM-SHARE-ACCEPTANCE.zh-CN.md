# 通过 iOS 系统分享菜单导入：后续验收范围

**P9 现状。** 2.11.0 的 app 声明文件打开类型、接收系统的打开 URL；包里唯一的 .appex 是 Live Activity Widget，不是 Share Extension。「文件」能打开文档、应用内选择器可入库和系统分享菜单能选择 Feather 扩展，是三件不同的事。不同文件提供方对 IPA、ZIP 或已解开的 .app 包所传的类型/能力也不同。

1. 从外部系统页面打开文件：检查精确文档 UTI、正常冷/热启动及安全作用域。用户明确同意后，才进入原导入/校验/CAS 路径；不启动签名或安装。普通 ZIP 不抢其他程序默认操作，不用宽泛类型让任意文件都假装适用。
2. 真分享：标准 com.apple.share-services 扩展必须由系统活动选择器呈现。显示只表示匹配单个项目的注册表示，不说明内容可信。扩展必须在获得文件表示后协调读取，检查真实结构与来源，拒绝伪装后缀。仅 URL 文本、不支持/多选/撤权与取消，不可偷偷存成成功。loadInPlaceFileRepresentation 返回 isInPlace=false 代表已发生系统临时复制；返回的临时 URL 不等于主 App 下一次仍有权限。参考 [Apple 的 NSItemProvider 原位读取契约](https://developer.apple.com/documentation/foundation/nsitemprovider/loadinplacefilerepresentation%28fortypeidentifier%3Acompletionhandler%3A%29)。
3. 持久交接：扩展可以在自己的 UI 内接收并结束，不支持通过私有方法强拉起主 App。跨进程的私有队列须使用双方获得授权且可用的共享容器。App Group 是签名配置许可，不是未签 IPA 自带权限；不能将“某证书可以签主程序”当作两个目标都获准。不能把 file URL 的文字当作跨进程授权。以可原子提交的收据、剩余空间预算及可回收的单份来源交接；原位能力不明确、只支持整份物化或空间不足时，20/30 GB 包须在 Feather 请求不必要复制之前提供「从文件中选择」替代。同样不能承诺第三方云盘不下载/缓存。参考 [App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups)、[extension context 打开 URL 的限制](https://developer.apple.com/documentation/foundation/nsextensioncontext/open%28_%3Acompletionhandler%3A%29)。
4. 真实验收：使用独立隔离的原创 sender，经 [系统活动控制器](https://developer.apple.com/documentation/uikit/uiactivityitemsconfiguration) 展示原生分享菜单，XCTest 从系统页选择 Feather 并点扩展内的原生确认。区分“已接收，等待打开 Feather”与“已校验且完成入库”；用户自行打开主 App，再核包 ID、源哈希、库里只有一条、重启仍可取、剩余缓存是否释放。反例含取消、伪后缀、丢失原件/授权、无受权共享组、没空间、只给临时副本、多选及已解包目录。独立发件人不能直接向目标的 app group 放 fixture。只调用 simctl openurl、直接启扩展或预填队列，不是本系统菜单验收。大包原位、真实系统授权与第三方物理设备行为分别留证。

这是后续验收协议，不是实现或真机通过报告；不和 P9 的预发布合并计算。
