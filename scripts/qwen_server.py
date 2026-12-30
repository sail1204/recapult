#!/usr/bin/env python3
"""
Persistent Qwen3 inference server for Recapult.

KV-cache strategy
-----------------
For Ask Alex requests the messages always begin with a fixed context
(system prompt + transcript + "I've read…" reply).  We tokenise that
context once, run it through the model to fill a KV cache, then reuse
that cache for every subsequent question on the same transcript.
Each question only pays the cost of its own new tokens, not the full
transcript again.  After every generation we trim the cache back to the
saved context length so the next question starts clean.

Protocol
--------
  stdin  → one JSON line per request:
             {"messages":[{"role":"...","content":"..."},...],
              "max_tokens":600, "temp":0.3}
             Add "stream":true for two-pass (draft → proofread) streaming.
  stdout → streaming: zero or more {"partial":"…"} lines, then {"text":"…"}
           non-streaming: {"text":"…"} or {"error":"…"}
  stderr → "READY" once model is loaded
"""
import sys, json, re, hashlib

STOP_SEQS   = ["<|im_end|>"]
SAFE_MARGIN = max(len(s) for s in STOP_SEQS)

THINK_RE   = re.compile(r"<think>.*?</think>", re.DOTALL)
SPECIAL_RE = re.compile(r"<\|[^|>]+\|>")

# transcript_key → {"cache": KVCache, "n_ctx": int}
_ctx_caches: dict = {}


def strip_all(text: str) -> str:
    text = THINK_RE.sub("", text)
    text = SPECIAL_RE.sub("", text)
    return text.strip()


def _apply_stops(text: str):
    for s in STOP_SEQS:
        idx = text.find(s)
        if idx != -1:
            return text[:idx], True
    return text, False


def _ensure_context_cached(model, tokenizer, context_msgs):
    """Prefill KV cache with the fixed context (transcript + system setup)."""
    import mlx.core as mx
    from mlx_lm.models.cache import make_prompt_cache

    key = hashlib.md5(json.dumps(context_msgs, sort_keys=True).encode()).hexdigest()
    if key in _ctx_caches:
        return _ctx_caches[key]

    sys.stderr.write("CACHE: building context cache…\n"); sys.stderr.flush()
    ctx_str    = tokenizer.apply_chat_template(
        context_msgs, tokenize=False, add_generation_prompt=False,
        enable_thinking=False
    )
    ctx_tokens = tokenizer.encode(ctx_str)
    n_ctx      = len(ctx_tokens)

    cache = make_prompt_cache(model)
    BATCH = 512
    for i in range(0, n_ctx, BATCH):
        chunk = mx.array(ctx_tokens[i : i + BATCH])[None]
        model(chunk, cache=cache)
    mx.eval([c.state for c in cache])

    entry = {"cache": cache, "n_ctx": n_ctx}
    _ctx_caches[key] = entry
    sys.stderr.write(f"CACHE: ready — {n_ctx} context tokens cached\n"); sys.stderr.flush()
    return entry


def _new_tokens(tokenizer, context_msgs, all_msgs):
    """Return the token ids that follow the cached context in the full prompt."""
    import mlx.core as mx
    ctx_str  = tokenizer.apply_chat_template(
        context_msgs, tokenize=False, add_generation_prompt=False,
        enable_thinking=False
    )
    full_str = tokenizer.apply_chat_template(
        all_msgs, tokenize=False, add_generation_prompt=True,
        enable_thinking=False
    )
    n_ctx       = len(tokenizer.encode(ctx_str))
    full_tokens = tokenizer.encode(full_str)
    new_toks    = full_tokens[n_ctx:]
    return mx.array(new_toks), len(new_toks)


def generate_cached(model, tokenizer, all_msgs, context_msgs, max_tok, sampler):
    """Non-streaming generation using context KV cache."""
    import mlx.core as mx
    from mlx_lm import generate as mlx_generate
    from mlx_lm.models.cache import trim_prompt_cache

    entry   = _ensure_context_cached(model, tokenizer, context_msgs)
    cache   = entry["cache"]
    n_ctx   = entry["n_ctx"]

    prompt, n_new = _new_tokens(tokenizer, context_msgs, all_msgs)

    output = mlx_generate(model, tokenizer, prompt=prompt,
                          max_tokens=max_tok, sampler=sampler, verbose=False,
                          prompt_cache=cache)

    n_gen = len(tokenizer.encode(output, add_special_tokens=False))
    trim_prompt_cache(cache, n_new + n_gen)

    output, _ = _apply_stops(output)
    return strip_all(output)


def stream_cached(model, tokenizer, all_msgs, context_msgs, max_tok, sampler):
    """Streaming generation using context KV cache; yields clean text chunks."""
    import mlx.core as mx
    from mlx_lm.generate import stream_generate
    from mlx_lm.models.cache import trim_prompt_cache

    entry  = _ensure_context_cached(model, tokenizer, context_msgs)
    cache  = entry["cache"]
    n_ctx  = entry["n_ctx"]

    prompt, n_new = _new_tokens(tokenizer, context_msgs, all_msgs)

    full      = ""
    emitted   = 0
    stopped   = False
    n_gen     = 0

    for response in stream_generate(model, tokenizer, prompt=prompt,
                                    max_tokens=max_tok, sampler=sampler,
                                    prompt_cache=cache):
        n_gen += 1
        full  += response.text
        full, stopped = _apply_stops(full)

        visible     = THINK_RE.sub("", full)
        think_open  = full.rfind("<think>")
        think_close = full.rfind("</think>")
        in_thinking = think_open != -1 and (think_close == -1 or think_open > think_close)

        safe_end = (min(think_open, len(visible)) if in_thinking
                    else (len(visible) if stopped
                          else max(emitted, len(visible) - SAFE_MARGIN)))
        safe_end = max(safe_end, emitted)

        if safe_end > emitted:
            chunk = SPECIAL_RE.sub("", visible[emitted:safe_end])
            if chunk:
                yield chunk
            emitted = safe_end

        if stopped:
            break

    visible = strip_all(full)
    if emitted < len(visible):
        remainder = visible[emitted:]
        if remainder:
            yield remainder

    trim_prompt_cache(cache, n_new + n_gen)


def generate_plain(model, tokenizer, messages, max_tok, sampler):
    """Non-streaming generation without caching (used for summaries)."""
    from mlx_lm import generate as mlx_generate
    prompt = tokenizer.apply_chat_template(
        messages, tokenize=False, add_generation_prompt=True,
        enable_thinking=False
    )
    output = mlx_generate(model, tokenizer, prompt=prompt,
                          max_tokens=max_tok, sampler=sampler, verbose=False)
    output, _ = _apply_stops(output)
    return strip_all(output)


def generate_streaming_plain(model, tokenizer, messages, max_tok, sampler):
    """Streaming without KV cache — used for summary requests."""
    from mlx_lm.generate import stream_generate
    prompt = tokenizer.apply_chat_template(
        messages, tokenize=False, add_generation_prompt=True,
        enable_thinking=False
    )
    full    = ""
    emitted = 0
    stopped = False

    for response in stream_generate(model, tokenizer, prompt=prompt,
                                    max_tokens=max_tok, sampler=sampler):
        full  += response.text
        full, stopped = _apply_stops(full)

        visible    = THINK_RE.sub("", full)
        think_open = full.rfind("<think>")
        think_close = full.rfind("</think>")
        in_thinking = think_open != -1 and (think_close == -1 or think_open > think_close)

        safe_end = (min(think_open, len(visible)) if in_thinking
                    else (len(visible) if stopped
                          else max(emitted, len(visible) - SAFE_MARGIN)))
        safe_end = max(safe_end, emitted)

        if safe_end > emitted:
            chunk = SPECIAL_RE.sub("", visible[emitted:safe_end])
            if chunk:
                sys.stdout.write(json.dumps({"partial": chunk}) + "\n")
                sys.stdout.flush()
            emitted = safe_end

        if stopped:
            break

    visible = strip_all(full)
    if emitted < len(visible):
        remainder = visible[emitted:]
        if remainder:
            sys.stdout.write(json.dumps({"partial": remainder}) + "\n")
            sys.stdout.flush()

    sys.stdout.write(json.dumps({"text": visible}) + "\n")
    sys.stdout.flush()


def main():
    if len(sys.argv) < 2:
        sys.stderr.write("ERROR: Usage: qwen_server.py <model_path>\n")
        sys.stderr.flush()
        sys.exit(1)

    model_path = sys.argv[1]

    try:
        from mlx_lm import load
        from mlx_lm.sample_utils import make_sampler
    except ImportError:
        sys.stderr.write("ERROR: mlx-lm not installed. Run: pip3 install mlx-lm\n")
        sys.stderr.flush()
        sys.exit(1)

    try:
        sys.stderr.write("LOADING\n"); sys.stderr.flush()
        model, tokenizer = load(model_path)
        sys.stderr.write("READY\n");   sys.stderr.flush()
    except Exception as e:
        sys.stderr.write(f"ERROR: {e}\n"); sys.stderr.flush()
        sys.exit(1)

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        try:
            req      = json.loads(raw)
            sampler  = make_sampler(temp=float(req.get("temp", 0.3)))
            max_tok  = int(req.get("max_tokens", 600))
            messages = req["messages"]

            if req.get("stream", False):
                if len(messages) <= 2:
                    # Summary: streaming without KV cache (prompt changes every time)
                    generate_streaming_plain(model, tokenizer, messages, max_tok, sampler)
                else:
                    # Chat: streaming with KV cache (fixed context + question)
                    context_msgs  = messages[:2]
                    question_msgs = messages[2:]

                    full = ""
                    for chunk in stream_cached(
                        model, tokenizer,
                        all_msgs=context_msgs + question_msgs,
                        context_msgs=context_msgs,
                        max_tok=max_tok, sampler=sampler
                    ):
                        full += chunk
                        sys.stdout.write(json.dumps({"partial": chunk}) + "\n")
                        sys.stdout.flush()

                    sys.stdout.write(json.dumps({"text": full.strip()}) + "\n")
            else:
                final = generate_plain(model, tokenizer, messages, max_tok, sampler)
                sys.stdout.write(json.dumps({"text": final}) + "\n")

        except Exception as e:
            sys.stdout.write(json.dumps({"error": str(e)}) + "\n")
        sys.stdout.flush()


main()
