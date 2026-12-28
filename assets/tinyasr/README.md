# Local ASR Runtime (`dkaraush/tinyasr`)

Pointe integrates [`dkaraush/tinyasr`](https://github.com/dkaraush/tinyasr) (pinned commit `fe093cb214523821999dc66caca0a5ba0d87c07e`, C ABI v9) via dynamic `dlopen` loading so Swift builds and headless CI tests stay 100% pure Swift with no Rust dependency.

Binary artifacts (`libtinyasr.dylib`, `.tzf`, `.onnx`, `.tpar`) are **never committed to Git**. Provision them locally or in release CI using:

```bash
# Host architecture + support models (silero_vad.onnx, tinypar.tpar) + default en-ru-uk model
make provision-tinyasr

# Universal (arm64 + x86_64) runtime + support models only (language packs downloaded in-app)
make provision-tinyasr-universal
```

All 37 upstream language packs (75 languages) can also be downloaded, verified (via exact Git blob SHA-1), switched, and removed directly inside **Pointe Studio → Dictation**.

## License & Attribution

- `tinyasr` and its acoustic/paragraph models: **GPL-3.0-or-later** (`dkaraush/tinyasr`)
- Training corpus: **YODAS v3** (`espnet/yodas3`, **CC BY 3.0**)
- Voice activity detection: **Silero VAD** (`snakers4/silero-vad`, **MIT**)
- Uzbek model collaboration: **kotib.ai**

See [`../../THIRD_PARTY_NOTICES.md`](../../THIRD_PARTY_NOTICES.md) and [`../../LICENSE`](../../LICENSE) for complete details.
