# 本地小模型服务：llama.cpp 的 llama-server（OpenAI 兼容 /v1/chat/completions），纯 CPU
# 供 LiteGate 的意图判断（路由选项 intent_engine = slm）与脱敏识别（控制台「脱敏」页的本地小模型）共用；模型不打进镜像，挂载到 /models
#
#   decision/slm/download-model.sh ~/apps/slm            # 下载 Qwen3.5-2B（缺省；加参数 0.8b 下载 0.8B），校验 SHA-256
#   docker build -t litegate-slm decision/slm
#   docker run -d --name slm --restart unless-stopped -p 4002:4002 -v ~/apps/slm:/models:ro litegate-slm
#   （或 docker compose --profile slm up -d，见仓库根的 docker-compose.yml）
#
# 然后在 LiteGate 运行参数里打开 slm_enabled；slm_url 缺省为 compose 内的 http://slm:4002（单独起的容器改成如 http://172.17.0.1:4002）

FROM debian:trixie-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends cmake g++ ninja-build curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
# Qwen3.5 是混合注意力（qwen35 架构），需要较新的 llama.cpp
ARG LLAMA_CPP_VERSION=v1.1.0
# ON：按构建机 CPU 优化（比通用版快）；镜像要在别的机器上运行时设为 OFF
ARG GGML_NATIVE=ON
# GitHub 直连不通时可换代理前缀，如 --build-arg GITHUB=https://gh-proxy.com/https://github.com
ARG GITHUB=https://github.com
WORKDIR /src
RUN curl -fsSL "${GITHUB}/ggml-org/llama.cpp/archive/refs/tags/${LLAMA_CPP_VERSION}.tar.gz" | tar xz --strip-components=1
# 静态链接 ggml（运行层只拷一个可执行文件）；不要 libcurl（不从网上拉模型）
RUN cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=${GGML_NATIVE} -DBUILD_SHARED_LIBS=OFF \
        -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
    && cmake --build build --target llama-server -j"$(nproc)"

FROM debian:trixie-slim
# libgomp1：ggml 的 OpenMP 线程池
RUN apt-get update && apt-get install -y --no-install-recommends libstdc++6 libgomp1 curl \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/build/bin/llama-server /usr/local/bin/llama-server
# SLM_PARALLEL：并发槽数，≥ LiteGate 的 slm_concurrency（NER 槽）+ 意图分类槽；SLM_CTX 是全部槽的总上下文（每槽 = SLM_CTX / SLM_PARALLEL，
# 4096 足够：识别一块 ≤ 800 字 + 提示词，意图判断看用户消息前 600 字）。
# 线程数不要超过空闲核数：与 LiteGate、Laya 同机时机器繁忙线程过多反而慢
# 缺省 2B（意图判断与识别都明显好于 0.8B，见 designs/D07）；换 0.8B：-e SLM_MODEL=/models/Qwen3.5-0.8B-Q4_K_M.gguf
ENV SLM_MODEL=/models/Qwen3.5-2B-Q4_K_M.gguf \
    SLM_PORT=4002 \
    SLM_THREADS=4 \
    SLM_PARALLEL=4 \
    SLM_CTX=16384
EXPOSE 4002
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s \
    CMD curl -fsS "http://127.0.0.1:${SLM_PORT}/health" || exit 1
# --jinja：用模型自带的聊天模板（chat_template_kwargs.enable_thinking 要靠它关掉 Qwen3.5 的思考）
CMD ["sh", "-c", "exec llama-server -m \"$SLM_MODEL\" --host 0.0.0.0 --port \"$SLM_PORT\" -t \"$SLM_THREADS\" -np \"$SLM_PARALLEL\" -c \"$SLM_CTX\" --jinja --no-webui"]
