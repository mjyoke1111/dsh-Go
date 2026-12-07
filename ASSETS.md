# 品牌、美术素材与字体说明 / Brand Artwork & Assets

**DSH Feather**（`mjyoke1111/dsh-Go`）是基于 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) 的 **AGPL-3.0** 衍生项目（见 [LICENSE](LICENSE) 与 [CREDITS.md](CREDITS.md)）。

## 品牌与美术素材边界

上游 `ccch1mneyyy/dsh-Go` 中的非 AGPL 品牌与吉祥物素材（包括原 DSH Go 鱼尾标识、Deepy 小鲸鱼、小粉鱼、鲸娘桌宠与贴纸、`app/assets/whale/` 鲸鱼图形以及 `docs/assets/` 展示图与社群二维码）**已全部从 DSH Feather 中移除**，未用于本项目的再发布。

DSH Feather 使用 100% 原创的 **AGPL-3.0** 品牌矢量图形与自适应桌面图标：

| 素材 | 位置 | 许可 |
|---|---|---|
| DSH Feather v2 品牌矢量图标（主工程） | `feather/assets/brand/dsh_feather.svg` | AGPL-3.0（原创） |
| DSH Feather v2 Android 纯矢量自适应桌面与通知图标 | `feather/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher*.xml`、`feather/android/app/src/main/res/drawable/ic_launcher_*.xml`、`feather/android/app/src/main/res/drawable/ic_stat_dsh.xml` | AGPL-3.0（原创） |
| DSH Feather v2 代码字体 | 复用 `gpt_markdown` 内置 `lib/fonts/JetBrainsMono-Regular.ttf`（`package: 'gpt_markdown'`），许可全文保留于 `feather/assets/fonts/OFL.txt` | SIL OFL 1.1 |
| 传统 v1 参考工程品牌矢量与自适应图标 | `app/assets/brand/`、`app/lib/ui/shell/brand_glyph.g.dart`、`app/android/app/src/main/res/mipmap-*/`、`app/android/app/src/main/res/drawable/ic_launcher_*` | AGPL-3.0（原创） |
| 图标生成脚本 | `app/tool/make_brand_mark.py`、`app/tool/make_feature_tiles.py` 等 | AGPL-3.0 |

- 专有许可的 Live2D 伙伴素材包（`whale-girl.zip`、Cubism Core 等）不包含在本仓库及 CI 构建中。
- 原上游 `app/android/app/src/main/assets/speech/` 中的端上 ONNX 语音判停模型（`silero_vad.onnx`、`smart-turn-v3.2-cpu.onnx`）与 `onnxruntime-android` 依赖已于 DSH Feather Milestone 3 彻底移除，`feather/` 与 `app/` 均不再随 APK 打包任何端上语音模型。
- 第三方代码、字体、功能图标与运行时组件保留各自原有许可证与署名，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- DeepSeek 名称与标识归其所有者所有；DSH Feather 是社区非官方项目（*Inspired by DeepSeek Harness*），与 DeepSeek 无关。
