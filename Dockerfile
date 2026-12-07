ARG RUBY_VERSION=4.0.10
FROM ruby:$RUBY_VERSION-slim AS base

# 基本システム依存関係をインストール(ベースイメージの後に出たセキュリティの修正も取り込む)
RUN apt-get update -qq && \
    apt-get upgrade -y && \
    apt-get install --no-install-recommends -y \
    curl \
    libsqlite3-0 \
    sqlite3 \
    && rm -rf /var/lib/apt/lists/*

# ビルドステージ
FROM base AS builder

# ビルド用依存関係をインストール
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y \
    build-essential \
    git \
    libyaml-dev \
    libsqlite3-dev \
    pkg-config \
    libvips-dev \
    libpng-dev \
    libjpeg-dev \
    libwebp-dev \
    libavformat-dev \
    libavcodec-dev \
    libavutil-dev \
    ffmpeg \
    && rm -rf /var/lib/apt/lists/*

# 作業ディレクトリを設定
WORKDIR /app

# Bundler 4.0のパス設定（ランナーステージと統一）
ENV BUNDLE_PATH="/usr/local/bundle"

# 依存関係ファイルをコピー
COPY --link Gemfile Gemfile.lock ./

# gemをインストール(Gemfile.lock のとおりに入れ、書き換えない)。ダウンロードした .gem はイメージに残さない
RUN BUNDLE_FROZEN=true bundle install --jobs 4 --retry 3 && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache

# アプリケーションコードをコピー
COPY --link . .

# アセットをプリコンパイルする(ダミーのシークレットを使う)。本番では、アセットはコンテナの起動のたびに
# bin/setup が作り直す。ここで作ったものは、アセットのボリュームを初めて作るときの中身になる
RUN SECRET_KEY_BASE_DUMMY=1 bin/rails assets:precompile

# 実行時ステージ
FROM base AS runner

# 実行時依存関係をインストール。ヘルスチェックは curl、ncurses-bin は管理ツールの画面の消去(clear)、
# inotify-tools は開発用の Procfile.dev.watch が使う
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y \
    procps \
    curl \
    sqlite3 \
    gzip \
    openssl \
    ncurses-bin \
    inotify-tools \
    libjemalloc2 \
    libvips42t64 \
    libpng16-16t64 \
    libjpeg62-turbo \
    libwebp7 \
    libavformat61 \
    libavcodec61 \
    libavutil59 \
    ffmpeg \
    && rm -rf /var/lib/apt/lists/*

# jemallocでメモリ断片化によるRSS肥大を抑制（Rails公式Dockerfileと同じ手法）
# sonameのみ指定することでCPUアーキテクチャ非依存にする
ENV LD_PRELOAD="libjemalloc.so.2"
# YJITを有効化（CPU時間の支配的なRubyコードを高速化）
ENV RUBY_YJIT_ENABLE="1"

# 作業ディレクトリを設定
WORKDIR /app

# セキュリティのため非rootユーザを作成
RUN groupadd --system --gid 1000 letter && \
    useradd letter --uid 1000 --gid 1000 --create-home --shell /bin/bash

# ビルダーステージから成果物をコピー
COPY --from=builder --chown=letter:letter /app /app
# gem は root の持ち物のままにし、実行するユーザ(letter)からは読むだけにする(Rails の既定の Dockerfile と同じ)
COPY --from=builder /usr/local/bundle /usr/local/bundle

# bundlerの環境変数を設定。/app/bin は PATH に入れない(bin/clean などが名前だけで動かないように。
# アプリのコマンドは bin/rails のように bin/ を付けて呼ぶ)
ENV BUNDLE_GEMFILE="/app/Gemfile"
ENV BUNDLE_PATH="/usr/local/bundle"

# 必要なディレクトリを適切な権限で作成
RUN mkdir -p \
    tmp/pids \
    tmp/cache \
    log \
    storage \
    public/uploads \
    && chown -R letter:letter /app

# エントリーポイントスクリプトをコピー
COPY --chown=letter:letter docker/entrypoint.sh /usr/bin/entrypoint.sh
RUN chmod +x /usr/bin/entrypoint.sh

# 非rootユーザに切り替え
USER letter

# ポートを公開
EXPOSE 3000

# エントリーポイントを設定
ENTRYPOINT ["entrypoint.sh"]

# デフォルトコマンド(Puma と Solid Queue を起動し、停止の合図を両方へ伝える)
CMD ["bin/docker-start"]
