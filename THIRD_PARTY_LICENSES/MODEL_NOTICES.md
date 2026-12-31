# Optional local models · 可选本地模型

The apps download these models separately on request. Each upstream grant
applies independently of the Tally license. The weights, vocabularies and
conversion packages are not covered by a Tally commercial agreement.
模型、词表、转换文件各自适用上游许可。再分发前请核对具体版本及附带材料。

- SenseVoiceSmall (int8 and fp32), FunAudioLLM / FunASR, Alibaba Group.
  https://huggingface.co/FunAudioLLM/SenseVoiceSmall
  FunASR Model License v1.1 and the SenseVoiceSmall commercial clarification
  are reproduced in SENSEVOICE_MODEL_LICENSE.md. Retain the source, authors
  and model name. https://github.com/QwenAudio/SenseVoice/blob/main/MODEL_LICENSE.md
- Qwen3-ASR-0.6B, Qwen Team, Apache-2.0.
  https://huggingface.co/Qwen/Qwen3-ASR-0.6B
- Whisper (tiny and turbo), OpenAI, MIT. See WHISPER_LICENSE.
  https://github.com/openai/whisper
- Paraformer Chinese, FunASR, Alibaba Group. Upstream model card (Apache-2.0)
  https://huggingface.co/funasr/paraformer-zh
- Parakeet TDT 0.6B v2 and v3, NVIDIA, Creative Commons Attribution 4.0
  International (CC-BY-4.0.txt, https://creativecommons.org/licenses/by/4.0/).
  https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2
  https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
  The sherpa-onnx distributions convert these models to ONNX and quantize
  them to int8. Tally downloads the converted packages without further changes.
- CAM++ Chinese speaker verification, 3D-Speaker, Alibaba Group, Apache-2.0.
  https://modelscope.cn/models/iic/speech_campplus_sv_zh-cn_16k-common

Conversion and packaging by the sherpa-onnx project and contributors.
Selected downloads use ONNX and some are quantized. For archive-specific
credits and additional terms, retain the files provided with each package.
https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models
https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models
The Apache License is in APACHE-2.0.txt. No endorsement is implied.
