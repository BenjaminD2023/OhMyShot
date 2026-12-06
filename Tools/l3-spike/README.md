# L3 spike

How the L3 choices were measured (Docs/ocr.md › L3 spike): formula recognition (PP-FormulaNet_plus-L on Core ML) and
document VLMs (PaddleOCR-VL-1.6 and GLM-OCR on MLX, and PaddleOCR-VL's language model on Core ML), for size,
accuracy, latency, memory, and energy; Unlimited-OCR 2 against the VLM pack (Docs/ocr.md › Unlimited-OCR 2); and
PaddleOCR-VL-1.8 against 1.6 (Docs/ocr.md › PaddleOCR-VL-1.8). Nothing here is built into the app; the models, the corpus's pictures, and the
Python environment stay outside the repository. `Tools/model-packs/formula_pack.py` reads the formula corpus through
`render.py` and `score.py`.

## Setup

```sh
L3=/some/scratch/dir            # outside the repository
uv venv $L3/venv --python 3.13
uv pip install --python $L3/venv/bin/python --exclude-newer 2026-10-04 \
  torch==2.14.1 torchvision==0.29.1 transformers==5.18.0 coremltools==9.0 mlx==0.32.3 mlx-vlm==0.7.4 \
  ftfy==6.3.1 numpy pillow safetensors tokenizers "huggingface-hub==1.33.0" psutil opencv-python-headless
uv venv $L3/venv-uocr --python 3.13      # Unlimited-OCR 2 came to mlx-vlm in 0.7.11 (2026-10-28)
uv pip install --python $L3/venv-uocr/bin/python --exclude-newer 2026-10-30 \
  mlx-vlm==0.7.11 mlx==0.32.4 transformers==5.22.0 tokenizers==0.23.3 huggingface-hub psutil pillow numpy
swiftc -O -o $L3/energy Tools/l3-spike/energy.swift -lIOReport
swiftc -O -o $L3/fprobe Tools/l3-spike/fprobe.swift
swiftc -parse-as-library -O -o $L3/fm_probe Tools/l3-spike/fm_probe.swift
```

The models, each in its own folder under `$L3/models`, at these revisions (all checked against the Hub's SHA-256):

| Repository | Revision | License |
| --- | --- | --- |
| PaddlePaddle/PP-FormulaNet_plus-L_safetensors | 6cc004a8e91ea3f3819b05317f40b290cbe99c2b | Apache-2.0 |
| PaddlePaddle/PaddleOCR-VL-1.6 | c5630abae1d940eafe0697512a0325494b02ab42 | Apache-2.0 |
| PaddlePaddle/PaddleOCR-VL-1.8 | ca6cbfe01cd8f7a226fdc4d0fcfed35f81695e0f | Apache-2.0 (model card; PaddleOCR 3.8.0's LICENSE) |
| zai-org/GLM-OCR | 2e85a62840ccac27daa451df36c736c4636b8628 | MIT |
| PaddlePaddle/PP-DocLayoutV3_safetensors | e4f489dc536556fc1be02b973ba06756e0d4a2ac | Apache-2.0 |
| mlx-community/Unlimited-OCR-2-8bit (baidu/Unlimited-OCR-2, converted by mlx-vlm) | 455c2df42a9df93fe4fbd945784d635d74b6261c | MIT |

```sh
PY=$L3/venv/bin/python Tools/l3-spike/fetch.sh PaddlePaddle/PP-FormulaNet_plus-L_safetensors $L3/models/PaddlePaddle_PP-FormulaNet_plus-L_safetensors
```

`fetch.sh` takes the weights and configurations (no repository code) with curl, resuming each file until it has its
size, and checks the SHA-256 of the large ones. Hugging Face's own client stalled here (xet transfers stopped at a few
megabytes); a single connection ran at 1–3 MB/s with resets. `pfetch.py URL DEST SIZE SHA256 [PARTS]` finishes a large
file with parallel Range requests, keeping what `DEST` already holds.

The corpus, in `$L3/corpus`:

```sh
P="$L3/venv/bin/python -I"; T=Tools/l3-spike
$P $T/render.py $L3/corpus                   # f01_s1.png … f40_d2.png: formulas.txt at 1x, 2x, and 2x dark
$P $T/render_font.py $L3/corpus              # f01_x2.png …, f01_p2.png …: STIX Two Math, TeX Gyre Pagella Math
swift run -c release --package-path Tools/ocr-bench ocr-bench --engine l1 --save $L3/corpus/bench
$P $T/tables.py $L3/corpus/tables $L3/corpus/bench   # 4 screen-style tables at 1x and 2x, and the bench's 2
$P $T/charts.py $L3/corpus/tables $L3/corpus/charts  # 8 more tables at 1x and 2x, and 6 charts at 1x and 2x
swift run -c release --package-path Tools/ocr-bench ocr-bench --real Tools/ocr-bench/real --case real- --engine l1 --save $L3/corpus/bench
```

`render.py` needs a TeX installation with xelatex (the formulas are drawn as `$\displaystyle …$` in a standalone
document, CJK in Hiragino Sans GB) and pdftoppm and ImageMagick; `tables.py` needs Google Chrome. The last line adds
the benchmark's 12 real regions, which stay out of the repository (Tools/ocr-bench/real). `$L3/corpus/screens` holds the
five whole captures those regions were cut from, at full size (`NAME-4k.png`) and at the 2000-pixel copies
(`NAME-2k.png`), each with `NAME-*.txt`, its regions' truths, joined (`vscode-gutter` left out: it repeats
`vscode-code`); `ocr-bench --real $L3/corpus/screens --case real- --engine l1+l2 --pack PACK --save DIR` reads them with
Vision and L2.

## Runs

```sh
M=$L3/models/PaddlePaddle_PP-FormulaNet_plus-L_safetensors
$P $T/formula_torch.py $M $L3/corpus out.json mps                 # PyTorch, the reference
$P $T/formula_convert.py $M $L3/coreml/formula 1024              # Core ML: encoder, stateful decoder step, int8 copies
$P $T/formula_coreml.py $M $L3/coreml/formula $L3/corpus out.json cpu cpu _int8
$P $T/score.py $L3/corpus out.json --render --worst
$L3/fprobe compile $L3/coreml/formula/encoder.mlpackage $L3/coreml/c   # then decoder.mlpackage
$L3/fprobe $L3/coreml/c cpu cpu 60                                     # native loads, steps, peak memory
$P $T/formula_picture.py $L3/corpus "f*_*.png" $M                 # the app's preparation against the processor's
$P $T/formula_picture.py $L3/corpus "f0[1-6]_*.png" --dump $L3/parity   # for OMSOCRTests' FormulaTests

$P $T/mlx_convert.py $L3/models/PaddlePaddle_PaddleOCR-VL-1.6 $L3/mlx/paddle-8 8   # 16 for bf16, or 4
L3=$L3 $T/vlm_all.sh paddle-8                                      # text, tables, formulas, with energy
$P $T/vlm_mlx.py $L3/mlx/paddle-8 "OCR:" screen.json $L3/corpus/screens/*.png
L3=$L3 $T/uocr_all.sh uocr2-8       # Unlimited-OCR 2: text, tables, whole screens, the tall page in bands, formulas
$P $T/screen_score.py $L3/corpus/screens screen.json "DIR/real-%s.l1+l2.txt"   # the known text found in whole screens
$P $T/vlm_text_coreml.py $L3/models/PaddlePaddle_PaddleOCR-VL-1.6 $L3/coreml/vlmtext
$P $T/vlm_text_speed.py $L3/coreml/vlmtext gpu
```

The Swift reader (Packages/OhMyShotVLM, Docs/ocr.md › The VLM pack) against mlx-vlm, stage by stage, and on the corpus.
`vlm-check` runs from SwiftPM, which can't compile Metal: it finds MLX's kernels in an `mlx.metallib` beside it, the
`default.metallib` an xcodebuild of mlx-swift (or the app's build) makes.

```sh
V=Packages/OhMyShotVLM; swift build -c release -Xswiftc -enable-testing --package-path $V --product vlm-check
cp build/Build/Products/Debug/OhMyShot\ Dev.app/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib $V/.build/release/mlx.metallib
$P $T/vlm_stages.py $L3/mlx/paddle-8 $L3/corpus/bench/en-ui.png "OCR:" en-ui.safetensors 256   # every stage, mlx-vlm
$V/.build/release/vlm-check $L3/mlx/paddle-8 en-ui.safetensors $L3/corpus/bench/en-ui.png VOCABULARY.json
$V/.build/release/vlm-check read PACK ocr text.json $L3/corpus/bench/*.png          # PACK: vlm_pack.py's folder
$P $T/vlm_score.py text $L3/corpus/bench text.json
```

`energy -- COMMAND` runs a command and prints the whole machine's energy over it (IOReport), less the idle power of the
3 s before it; `usage.py` gives a Python process's own peak footprint, Neural Engine footprint, CPU time, and CPU
energy (`proc_pid_rusage`).

## Notes

- **Score.** `score.py` compares normalized LaTeX tokens (token error rate, exact match) and, with `--render`, draws
  each reading with the same preamble as its truth: "same render" counts readings whose pixels match the truth's.
  Readings that draw the same formula with other markup (`array` for `pmatrix`) count as errors in both.
- **Dark pictures.** PP-FormulaNet reads dark ink on light paper: 0% on the dark renders as they are, 95% inverted
  (`darkfix.py`, on the border's brightness). The VLMs read them as they are.
- **Core ML state.** coremltools 9.0 with torch 2.14 converts a KV cache held as Core ML state (`toy_state.py`);
  on macOS 27.2 beta it runs on every compute unit. `ctfix.py` is the NumPy 2.5 fix from Tools/l2-spike.
- **GLM-OCR's config.** Its `vision_config` now carries `rope_parameters`, which mlx-vlm 0.7.4 refuses; its theta
  (10000) is mlx-vlm's default, so the spike converted a copy of the folder with that key removed.
- **Quantizing.** coremltools 9.0 crashed (segmentation fault) quantizing PaddleOCR-VL's language model to 4-bit
  blocks; 8-bit per channel worked.
- **MLX's size.** The Python wheel's `libmlx.dylib` is 20.1 MB and `mlx.metallib` 181.5 MB. Building mlx-swift
  0.32.3 with xcodebuild needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`), not installed
  here, so its own size wasn't measured.
- **Energy.** On macOS 27.2 beta IOReport's CPU and ANE energy channels read 0; only the GPU's counts. CPU energy is
  each process's own, from `usage.py`.
- **Foundation Models.** `fm_probe` prints what the system model says of itself (availability, `.vision`, variant,
  context, languages) and asks it to transcribe `<dir>/<id>.png` for each id, writing `<id>.fm-<name>.txt`; score
  those against the bench's `.truth.txt` files (`--save`). On this Mac it ends at availability (Docs/ocr.md ›
  Foundation Models).

PaddleOCR-VL-1.8 against the installed pack, with the app's own Swift reader (Packages/OhMyShotVLM's `vlm-check read`;
build it with `swift build -c release --product vlm-check -Xswiftc -enable-testing` in that package and copy
`mlx-swift_Cmlx.bundle`'s `default.metallib` beside it as `mlx.metallib`; if `metal` says the Metal Toolchain is missing
though `xcodebuild -showComponent MetalToolchain` says installed, build with
`TOOLCHAINS=com.apple.dt.toolchain.Metal.<version>`, the toolchain's identifier from that command):

```sh
$P Tools/model-packs/vlm_pack.py convert $L3/models $L3/mlx/paddle18-8
V=Packages/OhMyShotVLM/.build/out/Products/Release/vlm-check   # PACK: a pack's folder, or the conversion
$V read PACK table out/table.json $L3/corpus/tables/*.png && $P $T/vlm_score.py table $L3/corpus/tables out/table.json
$V read PACK chart out/chart.json $L3/corpus/charts/*.png && $P $T/vlm_score.py chart $L3/corpus/charts out/chart.json
$P $T/vlm_stages.py $L3/mlx/paddle18-8 PICTURE "Table Recognition:" stages.safetensors 512   # then, for parity:
$V $L3/mlx/paddle18-8 stages.safetensors PICTURE
```

