# Concurrent agents (multi-slot serving)

`vx serve` uses continuous batching across request slots. The `beefast serve`
wrapper defaults to `--slots 1`; for concurrent agents launch `vx serve`
directly (or pass `--extra-args`) with explicit slots/active cap, row budget and
KV pool size:

```bash
cd ~/BeeFast
export VX_CPU_ISA=scalar VX_AUTO_VRAM_PLAN=0 VX_TP_HOST_FP16=0
export VX_ASSETS_DIR="$PWD/assets"
export VX_DFLASH2_MODEL=/path/to/dflash2_qwen4 VX_DFLASH2_BLOCK=16
export VX_DFLASH2_VOCAB=/path/to/qwen4_ko_vocab64k_ids.txt
export VX_DFLASH2_Q8=1 VX_DFLASH2_Q4=0
export VX_VTQ_QP=1 VX_VOLTA_VTQ_DIRECT=1 VX_GDN_FUSE_NORM=1 VX_QSA_ALL_FUSE=1
export VX_DECODE_PHASES=1 VX_MMAP_PREFETCH=0
export VX_KV_POOL_PAGES=4096   # 4 slots x 64K ctx / 64-token pages; 8192 for 4x128K in i8
export VX_PF_DENSE_ALL=1 VX_PF_MOE_ZEROSYNC=0 VX_PF_FA2_DENSE=1 VX_PF_FA2_SPARSE=1
./build-qwen4/vx serve /path/to/Swift-Qwen4-35B-A3B-VTQ-4.0bpw-00001-of-00002.gguf \
  --stages 0,1 --parallel tp_ep --stage-link host \
  --slots 4 --max-active 4 --rows 64 --ctx 65536 --kv f16 --opt-in pf_hi \
  --ple-map --no-relax --mix interleave --decode-gap-ms 200 \
  --park 0 --no-reuse --max-queue 16 --queue-timeout-s 600 \
  --host 127.0.0.1 --port 8094
```

Notes:
- `beefast serve` passes `--stage-link auto`: the direct link when
  the IOMMU, BAR1 and store checks pass, else the host link;
  `[vx] tp_ep link:` in the log names it. `--stage-link host` forces
  the host. `VX_TP_P2P_SKIP_PRECHECK=1` skips only the IOMMU and BAR1
  check; the tables below were measured with host.
- `--slots N` sizes per-slot KV/state; `--max-active N` caps active requests;
  `--rows 64` gives each of 4 DFlash2 requests the full 16-row draft budget
  (auto rows for slots>=3 is 32).
- `--ctx` is per slot. For N>1 with ctx>16384 the automatic paged-KV pool trims
  aggregate capacity, so set `VX_KV_POOL_PAGES = N * ceil(ctx / 64)` (e.g. 4 x
  64K f16 = 4096 pages; 4 x 128K = 8192 pages). Never let host KV spill
  (`KvTier::Ram`) engage on a 16 GB host with PLE resident.
- `VX_PF_HI=1` env without `--opt-in pf_hi` fails; pass `--opt-in pf_hi` (and
  `--opt-in pf_hi,kv_int8` for i8). q4 is experimental/lossy only and was not
  tested in these runs.
- One prefill chunk runs per scheduler tick; with `--mix interleave` decoders
  run between chunks, but prompts <=256 tokens are boosted ahead of decode, so
  short prompts serialize prefills (TTFT rises with N). `--mix separate` blocks
  decoders for the whole prefill.
- `--park 0 --no-reuse` is used below for cold-repeatable capacity numbers.
  Real multi-turn agents should enable prefix/park reuse.

## Measured on the reference rig (2x V100-PCIE-16GB)

Setup: f16 KV, 4 slots x 64K ctx, `VX_KV_POOL_PAGES=4096`, stock KO
DFlash2-B16 drafter with 64K vocab, greedy T=0, thinking off, `--no-reuse`,
`--park 0`, HTTP streaming `/v1/chat/completions`, 128 max output tokens, 2
measured repetitions after warm-up per point. Peak VRAM ~12,566 MiB GPU0 /
~14,024 MiB GPU1. Zero errors/timeouts on all short-context runs.

### Short-context concurrency scaling (1-4 agents)

**Best case** = natural code prompt (`code_c1`, 78 prompt tokens; DFlash2
acceptance high). **Worst case** = natural agent/prose prompt (`agent`, 91
prompt tokens; DFlash2 acceptance low).

| Agents | Best: combined decode tok/s | Best: combined E2E tok/s | Best: per-agent tok/s | Best mean TTFT | Worst: combined decode tok/s | Worst: combined E2E tok/s | Worst: per-agent tok/s | Worst mean TTFT |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 228.1 | 171.1 | 228.1 | 277 ms | 120.8 | 99.5 | 120.8 | 322 ms |
| 2 | 415.4 | 303.0 | 194.4 | 175 ms | 209.4 | 169.8 | 99.5 | 216 ms |
| 3 | 412.4 | 300.0 | 124.7 | 237 ms | 257.5 | 200.3 | 82.0 | 288 ms |
| 4 | **487.3** | **333.5** | 105.4 | 307 ms | **292.1** | **221.4** | 67.4 | 359 ms |

Combined decode = total completion tokens across all streams over the overlap
of their decode phases; E2E includes TTFT/prefill. At 4 agents the best-case
combined decode reaches ~487 tok/s (not the 500 tok/s single-stream target; that
is a single-code-stream benchmark, see main README headline).
The 4-slot server config is slower on 1 stream than the standalone single-slot
bench headline (403.8 tok/s decode).

### Context + prefill sweep (f16, N=4 max concurrency, partial run)

Long synthetic fillers (code-source vs docs/prose), single-stream prefill
measured with N=1 max_tokens=1; combined prefill at N=4 is total prompt tokens /
max TTFT (serialized chunked prefills).

| Filler | Prompt tokens | N=1 prefill tok/s | N=4 combined prefill tok/s | N=4 combined decode tok/s | N=4 E2E tok/s | N=4 TTFT mean / max |
|---|---:|---:|---:|---:|---:|---:|
| Best code | 4,192 | 727.5 | 577.6 | 389.4 | 16.9 | 16.4 / 29.0 s |
| Best code | 17,276 | 764.0 | 976.9 | 360.0 | 7.1 | 42.4 / 70.7 s |
| Best code | 35,821 | 1,042.6 | 1,058.4 | 368.3 | 3.7 | 82.9 / 135.4 s |
| Worst prose | 3,951 | 1,057.9 | 681.5 | 486.9 | 21.1 | 13.4 / 23.2 s |
| Worst prose | 17,901 | 1,020.7 | 994.8 | 394.9 | 7.0 | 43.3 / 72.0 s |

Caveats: This sweep was interrupted before the 64K context points and the i8
(4x128K) mode finished; the 64K prompt point also hit a prompt-length error in
the test generator. Over the host link the server prefill is about 0.7-1.1k
tok/s, so long prefills dominate TTFT in this table. Over the direct link with
pf_hi one agent reads 16,000 tokens at 4,405 tok/s and writes code at 328
tok/s, with the first token of a short prompt after 116 ms; those figures come
from another PC, two Tesla V100-PCIE-16GB at 250 W, not the reference rig.
`VX_TP_LL8=1` brings the small packets back, which wrote 162 tok/s there. The
6,055 tok/s headline stays the dedicated `vx-prefill` number. A long prefill
still pauses the writers. Full raw JSON: `conc_matrix_f16.json`
(when complete) / `conc_matrix_f16.out`; earlier 256-token fixed 4-slot f16 run:
`conc_http_fixed.json` (N=1..4 combined decode 122.9/164.7/189.1/250.5 tok/s on
the agent prompt).

## Maximum context per agent

With the stock DFlash2 drafter (Qwen4 body = 30 GDN + 10 QSA layers; per-card
KV f16 = 11.25 KiB/token plus indexer; 31.7 MiB state/slot; GPU1 also holds the
drafter) and ~700 MiB safety margin, with `VX_KV_POOL_PAGES` set to the full
allocation and `--ctx` per slot:

| Concurrent agents | f16 (default) | i8 / k8v4 (lossy opt-in) | q4 (experimental/lossy opt-in, not tested) |
|---:|---|---|---|
| 1 | 256K | 512K | 1M |
| 2 | 128K | 256K | 512K |
| 3 | 128K (ceiling ~146K) | 128K | 256K |
| 4 | 64K (ceiling ~109K; 96K borderline) | 128K | 192K safe / 256K tight |

Without `VX_KV_POOL_PAGES`, the auto pool for 4 slots at 64K is only ~90K tokens
total (~22.5K average per agent), not 4 x 64K. `--ctx 262144` at 4 slots f16
does not fit in 16 GB/card. Quantized KV modes are explicit lossy opt-ins; f16
is the quality default. q4 was not benchmarked (experimental only).

## What is still needed (lessons from 1CatRT)

1CatRT (1CatAI/1CatRT) reports much higher aggregate concurrency on 4x
V100-32GB SXM2 NVLink + NVFP4 (e.g. 4,442 tok/s across 16 streams, 3,661 tok/s
across 24 coding agents). Lessons for BeeFast:
- shared token-budgeted KV pool + `--max-concurrency` up to 16-64 instead of
  rigid per-slot KV and manual `VX_KV_POOL_PAGES`;
- dedicated prefill lane / mini-PD so prefill does not stall decode streams;
- prefix/session reuse across agent turns (and avoid redundant state copies);
- compact DFlash2 draft KV ring and CUDA graph/bucket tuning;
- report aggregate tok/s, per-stream round latency, p50 TTFT and cache hit
  rates for separate workloads (code, file rewrite, prose, long context).
