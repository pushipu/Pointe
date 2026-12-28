# Third-Party Notices & Model Attribution

Pointe is licensed under the **GNU General Public License v3.0 or later (GPL-3.0-or-later)** — see [`LICENSE`](LICENSE).

Pointe incorporates and downloads third-party open-source software, neural network weights, and dataset-derived models listed below.

---

## 1. tinyasr (Engine, Acoustic Models & Paragraph Restoration)

- **Project:** [`dkaraush/tinyasr`](https://github.com/dkaraush/tinyasr)
- **Author:** Denis Karaush (`@dkaraush`)
- **Pinned Upstream Commit:** [`fe093cb214523821999dc66caca0a5ba0d87c07e`](https://github.com/dkaraush/tinyasr/tree/fe093cb214523821999dc66caca0a5ba0d87c07e) (C ABI v9)
- **License:** **GNU General Public License v3.0 or later (GPL-3.0-or-later)**
- **Components Used:**
  - Native dynamic library (`libtinyasr.dylib`) compiled unmodified from the pinned upstream Rust crate (`cargo rustc --release --features c-api --crate-type cdylib`) via [`scripts/provision-tinyasr.py`](scripts/provision-tinyasr.py).
  - Quantized INT4 Zapformer/Zipformer acoustic language packs (`models/*.tzf.gz`, 37 packs covering 75 languages and script variants), downloaded on demand directly from `https://raw.githubusercontent.com/dkaraush/tinyasr/fe093cb214523821999dc66caca0a5ba0d87c07e/models/` and verified against their exact Git blob SHA-1 checksums.
  - Automatic paragraph splitting model (`models/tinypar.tpar.gz`).
- **Source Availability:** Full source code for both Pointe and the exact pinned commit of `tinyasr` is publicly available on GitHub; see [`assets/tinyasr/manifest.json`](assets/tinyasr/manifest.json) and [`assets/tinyasr/README.md`](assets/tinyasr/README.md) for reproducible build instructions.

---

## 2. YODAS v3 Training Corpus Attribution

As documented by `dkaraush/tinyasr`, the `tinyasr` acoustic models were trained primarily on:

- **Dataset:** [YODAS v3](https://huggingface.co/datasets/espnet/yodas3) (ESPnet)
- **License:** [Creative Commons Attribution 3.0 Unported (CC BY 3.0)](https://creativecommons.org/licenses/by/3.0/)
- **Attribution Note:** YODAS v3 is a multilingual corpus compiled from Creative Commons-licensed YouTube audio; please refer to the [YODAS v3 dataset card](https://huggingface.co/datasets/espnet/yodas3) for per-source creator attribution.

---

## 3. Silero VAD

- **Project:** [`snakers4/silero-vad`](https://github.com/snakers4/silero-vad)
- **Component Used:** Voice Activity Detection ONNX model (`silero_vad.onnx`, redistributed via `dkaraush/tinyasr/models/silero_vad.onnx.gz`).
- **License:** MIT License

```text
MIT License

Copyright (c) 2020-present Silero Team

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 4. Uzbek Model Collaboration

As documented in `dkaraush/tinyasr`'s Attribution section:

- The Uzbek ASR model (`models/uz.tzf.gz`) was trained in collaboration with **[kotib.ai](https://kotib.ai/)**, which contributed to dataset collection and benchmarking.
