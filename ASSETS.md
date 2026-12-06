# 品牌、美术素材与端上模型说明 / Assets & On-Device Models

**DSH Feather**（`mjyoke1111/dsh-Go`）是基于 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) 的 **AGPL-3.0** 衍生项目（见 [LICENSE](LICENSE) 与 [CREDITS.md](CREDITS.md)）。

## 品牌与美术素材边界

上游 `ccch1mneyyy/dsh-Go` 中的非 AGPL 品牌与吉祥物素材（包括原 DSH Go 鱼尾标识、Deepy 小鲸鱼、小粉鱼、鲸娘桌宠与贴纸、`app/assets/whale/` 鲸鱼图形以及 `docs/assets/` 展示图与社群二维码）**已全部从 DSH Feather 中移除**，未用于本项目的再发布。

DSH Feather 使用原创的 **AGPL-3.0** 品牌图形与自适应桌面图标（如几何羽毛标识、浅雾/夜幕/寒霜/墨黑及开发版青绿配色图标）：

| 素材 | 位置 | 许可 |
|---|---|---|
| DSH Feather 品牌标识与矢量路径 | `app/assets/brand/`、由 `app/tool/make_brand_mark.py` 生成的 `app/lib/ui/shell/brand_glyph.g.dart` | AGPL-3.0（原创） |
| Android 自适应桌面图标 | `app/android/app/src/main/res/mipmap-*/`、`app/android/app/src/main/res/drawable/ic_launcher_*` | AGPL-3.0（原创） |
| 工具脚本 | `app/tool/make_brand_mark.py`、`app/tool/make_feature_tiles.py` 等 | AGPL-3.0 |

- 专有许可的 Live2D 伙伴素材包（`whale-girl.zip`、Cubism Core 等）不包含在本仓库及 CI 构建中（`--no-companion`）。
- 第三方代码、字体、功能图标与运行时组件保留各自原有许可证与署名，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- DeepSeek 名称与标识归其所有者所有；DSH Feather 是社区非官方项目（*Inspired by DeepSeek Harness*），与 DeepSeek 无关。

## 端上语音模型

语音通话的判停模型放在 `app/android/app/src/main/assets/speech/`，随 APK 打包，按各自的开源许可证使用。
要重新下载并校验，运行 `python3 app/tool/fetch_speech_models.py`。

| 文件 / 版本 | 固定来源 | SHA256 | 许可 |
|---|---|---|---|
| `silero_vad.onnx` / Silero VAD v6.2 | [snakers4/silero-vad, be95df9](https://raw.githubusercontent.com/snakers4/silero-vad/be95df9152c0d7618fa1edfeb296fc3dae32376f/src/silero_vad/data/silero_vad.onnx) | `1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3` | MIT；同目录 `silero-LICENSE.txt` |
| `smart-turn-v3.2-cpu.onnx` / smart-turn v3.2 int8 | [pipecat-ai/smart-turn-v3, f766f81](https://huggingface.co/pipecat-ai/smart-turn-v3/resolve/f766f81d3cfdf7737ac64aad813d91bbfd56bf93/smart-turn-v3.2-cpu.onnx) | `2bb026316b14a660486a75b1733cd3fbab8c2fd0314dc9af7be49f8cca967e4f` | BSD-2-Clause；同目录 `smart-turn-LICENSE.txt` |

前端按 [smart-turn 的官方推理示例](https://github.com/pipecat-ai/smart-turn/blob/main/inference.py)
使用 Whisper 8 秒特征，含补齐后的波形标准化 `do_normalize=True`。
Android / JVM 的 ONNX Runtime 均固定 1.27.0（MIT）。
