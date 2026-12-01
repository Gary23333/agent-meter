# macOS 在线更新

发行版启动后会自动检查更新，也可在菜单栏面板的「⋯」菜单选择「检查更新…」。发现新版本时由用户确认安装。首个带 Sparkle 的版本通过 DMG 手动安装。从该版本开始，Sparkle 会优先尝试与当前版本匹配的差分包，完整 ZIP 用于其他版本及差分失败时回退。[Sparkle 差分更新](https://sparkle-project.org/documentation/delta-updates/)

## 构建与生成更新包

发行构建继续使用 Developer ID 和 Apple 公证，应用和数据目录沿用原有标识。`VERSION` 同时写入显示版本和 `CFBundleVersion`，每次发布使用递增的版本号。应用固定使用 Sparkle 2.10.1 和 AgentMeter 专用 Ed25519 公钥。对应的私钥保存在发布 Mac 的钥匙串，Sparkle 账户名为 `local.agent-meter.menubar.release`。[Sparkle 发行包](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1)

```sh
SIGN_MODE=dist AGENT_METER_APP_OUTPUT="$PWD/release/新版本/Agent 用量.app" sh scripts/build-dmg.sh

SPARKLE_BIN_DIR=/path/to/sparkle/bin python3 scripts/update_release.py stage \
  'release/新版本/Agent 用量.app' 'release/新版本/update' \
  'release/上一版/Agent 用量.app'
```

首次发布时省略最后的上一版参数。以后传入上一版交付时保存的原始签名 App，或从上一版正式 ZIP 解出的 App。生成脚本先打包完整 ZIP，再对该 ZIP 中的目标 App 生成差分，实际应用补丁并核对文件、权限、符号链接和代码签名。清单、ZIP 和 `.delta` 均由独立密钥签名。请保留每次发布的原始 ZIP，供下次生成差分。

开发构建只有显式传入 `AGENT_METER_UPDATE_PUBLIC_KEY_FILE` 才启用检查。独立验证可同时指定 `AGENT_METER_UPDATE_FEED_URL=http://127.0.0.1:端口/agentmeter/appcast.xml`，并用不同的版本号制作两份测试 App；正式构建使用 HTTPS。

## 发布到更新源站

公网清单路径是 `https://update.joycine.xyz/agentmeter/appcast.xml`。它沿用 JoyCineBox 的 Cloudflare Tunnel 和 5.27 源站，AgentMeter 包放在 `/home/Guan/joycinebox-updates/public/agentmeter`。首次配置时，将 [Caddy 路由](../scripts/update-server/Caddyfile) 合入源站配置，并使该清单绕过 CDN 缓存。清单返回 `Cache-Control: no-store`，带版本号的包可缓存。

```sh
SPARKLE_BIN_DIR=/path/to/sparkle/bin sh scripts/deploy-update.sh 'release/新版本/update'
```

脚本验证签名、校验和与 App 公证，先上传版本包，再原子切换清单。发布完成后，在上一版独立测试副本中检查更新，确认下载 `.delta`、重新启动并显示新版本；用更早的版本或独立清单验证完整 ZIP 路径。
