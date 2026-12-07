#!/bin/bash
set -e

# Dockerエントリーポイント。環境変数を確かめ、bin/setup(データベースの準備とアセットの作成)を実行してから、
# 渡されたコマンド(bin/docker-start)に置き換わる。停止の合図は、置き換わる前はこのスクリプトが受け、
# 置き換わったあとは bin/docker-start が Puma と Solid Queue に伝える

cd /app

export BUNDLE_GEMFILE=/app/Gemfile
export BUNDLE_PATH=/usr/local/bundle
export PATH="/usr/local/bundle/bin:$PATH"

echo "=== アプリケーション開始 ==="

# 必要な環境変数を検証
validate_environment() {
    echo "環境変数を検証中..."

    # 必須環境変数のチェック
    if [ -z "$ACTIVITYPUB_DOMAIN" ]; then
        echo "ERROR: ACTIVITYPUB_DOMAINが必要です"
        echo "docker-compose.ymlまたは.envファイルでACTIVITYPUB_DOMAINを設定してください"
        exit 1
    fi

    # プロトコルのデフォルト設定
    if [ -z "$ACTIVITYPUB_PROTOCOL" ]; then
        if [ "$RAILS_ENV" = "production" ]; then
            echo "WARNING: ACTIVITYPUB_PROTOCOLが設定されていません、httpsをデフォルトとします"
            export ACTIVITYPUB_PROTOCOL=https
        else
            echo "INFO: ACTIVITYPUB_PROTOCOLが設定されていません、httpをデフォルトとします"
            export ACTIVITYPUB_PROTOCOL=http
        fi
    fi

    # SOLID_QUEUE_IN_PUMAのデフォルト設定
    if [ -z "$SOLID_QUEUE_IN_PUMA" ]; then
        if [ "$RAILS_ENV" = "production" ]; then
            export SOLID_QUEUE_IN_PUMA=false
            echo "INFO: SOLID_QUEUE_IN_PUMAを本番環境デフォルト（false）に設定"
        else
            export SOLID_QUEUE_IN_PUMA=true
            echo "INFO: SOLID_QUEUE_IN_PUMAを開発環境デフォルト（true）に設定"
        fi
    fi

    # 本番では SECRET_KEY_BASE(または、それを入れた credentials を開く鍵)が要る。起動のたびに作り直すと、
    # ログインやプッシュ通知の購読解除のリンクが再起動のたびに使えなくなるので、作らずに止める
    # (Mastodon も設定が無ければ起動しない)
    if [ "$RAILS_ENV" = "production" ] && [ -z "$SECRET_KEY_BASE" ] && [ -z "$RAILS_MASTER_KEY" ] && [ ! -f config/master.key ]; then
        echo "ERROR: SECRET_KEY_BASEが設定されていません"
        echo "       .env に SECRET_KEY_BASE=<bin/rails secret の出力> を書いてから、コンテナを作り直してください"
        exit 1
    fi

    # 本番環境での追加チェック
    if [ "$RAILS_ENV" = "production" ]; then
        echo "本番環境設定を確認中..."

        if [ "$ACTIVITYPUB_DOMAIN" = "localhost" ] || echo "$ACTIVITYPUB_DOMAIN" | grep -q "localhost"; then
            echo "WARNING: 本番環境でlocalhostドメインが設定されています"
        fi

        if [ "$ACTIVITYPUB_PROTOCOL" != "https" ]; then
            echo "WARNING: ActivityPubはHTTPS必須です。本番環境ではhttpsを使用してください"
        fi

        if [ -z "$VAPID_PUBLIC_KEY" ] || [ -z "$VAPID_PRIVATE_KEY" ]; then
            echo "WARNING: VAPIDキーが設定されていません。WebPush機能は無効です"
            echo "         以下のコマンドでVAPIDキーを生成してください:"
            echo "         bin/rails webpush:generate_vapid_key"
        fi

        # 必須設定の最終チェック
        missing_keys=""
        if [ -z "$VAPID_PUBLIC_KEY" ]; then
            missing_keys="$missing_keys VAPID_PUBLIC_KEY"
        fi
        if [ -z "$VAPID_PRIVATE_KEY" ]; then
            missing_keys="$missing_keys VAPID_PRIVATE_KEY"
        fi

        if [ -n "$missing_keys" ]; then
            echo "WARNING: 以下の必須設定が不足しています:$missing_keys"
        fi
    fi

    echo "OK: 環境変数検証完了"
    echo "  ドメイン: $ACTIVITYPUB_DOMAIN"
    echo "  プロトコル: $ACTIVITYPUB_PROTOCOL"
    echo "  環境: ${RAILS_ENV:-development}"
    echo "  Solid Queue in Puma: ${SOLID_QUEUE_IN_PUMA:-true}"
}

# bin/setup の実行中に停止の合図を受けたら、bin/setup が終わったところで、サーバを起動せずに終わる
# (PID 1 は、ハンドラの無い合図を受け取らない)。exec のあとは bin/docker-start が合図を受ける
trap 'echo "停止の合図を受けたので、サーバを起動せずに終了します"; exit 0' TERM INT

# メイン実行
main() {
    validate_environment

    # ボリュームが空のときのために、書き込み先のディレクトリを作る
    mkdir -p tmp/pids log storage 2>/dev/null || true

    # 環境変数設定
    RAILS_ENV=${RAILS_ENV:-development}

    # 依存関係の確認（インストールはDockerfileで完了済み）。マウントした作業ツリーの Gemfile.lock が
    # イメージの gem と合わないときに気づけるよう、結果を出す
    echo "依存関係の確認中..."
    if BUNDLE_FROZEN=true bundle check > /dev/null 2>&1; then
        echo "OK: 依存関係が正常です"
    else
        echo "WARNING: 依存関係に問題がありますが続行します"
    fi

    # bin/setupを環境変数付きで実行（bundle installとサーバ起動をスキップ）。
    # アセットはスキップしない: /appはbind-mountされておりイメージビルド時の
    # プリコンパイル結果は古くなる。ビューで新しいTailwindクラスを使うと
    # CSSに含まれずスタイルが欠落するため、起動時に毎回再ビルドする(数秒)。
    # SECRET_KEY_BASE は、渡されていればそのまま引き継ぐ。無ければ bin/setup が .env の値を使い、
    # それも無ければ Rails の既定(本番では credentials)に任せる。
    # 前回の起動が残した tmp/pids/server.pid は bin/setup が消す
    echo "bin/setupを実行中..."
    RAILS_ENV="${RAILS_ENV}" SKIP_BUNDLE_INSTALL=true SKIP_PROCESS_MANAGEMENT=true bundle exec ruby bin/setup --skip-server

    echo "=== アプリケーション準備完了 ==="

    echo "Railsサーバを開始中..."
    echo "アクセス可能: $ACTIVITYPUB_PROTOCOL://$ACTIVITYPUB_DOMAIN"
    echo ""

    # メインコマンドを実行
    exec "$@"
}

# メイン関数を実行
main "$@"
