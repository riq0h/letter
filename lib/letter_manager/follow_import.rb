# frozen_string_literal: true

require 'csv'

module LetterManager
  # Mastodon のフォローの書き出し(following_accounts.csv)を読み、このサーバのアカウントでフォローする。
  # 読み方は Mastodon の Form::Import と同じ(見出しの無いファイルは、1列目をアドレスとして読む)。
  # 「Show boosts」「Notify on new posts」「Languages」は、フォローの設定として使う。
  # フォロー済みの相手は、設定だけを変える(どちらも Mastodon の BulkImportRowService と同じ)
  class FollowImport
    class Error < StandardError; end

    HEADERS = ['Account address', 'Show boosts', 'Notify on new posts', 'Languages'].freeze
    # Mastodon の Form::Import の上限(20MB・20,000行)の2倍
    FILE_SIZE_LIMIT = 40 * 1024 * 1024
    ROWS_LIMIT = 40_000
    # 続けてフォローするときの間隔(秒)。同じサーバの相手が続いても、問い合わせを詰めて送らない
    PAUSE = 0.5

    Row = Data.define(:acct, :options)

    def initialize(path, actor = Actor.local.order(:created_at, :id).first)
      @path = path.to_s
      @actor = actor
    end

    # フォローする前の確認。フォロー済みの相手と、まだフォローしていない相手に分ける
    def preview
      return { 'status' => 'no_account' } unless actor

      following, new_rows = rows.partition { |row| following?(row.acct) }
      { 'status' => 'ok', 'username' => actor.username, 'following' => following.map(&:acct),
        'new' => new_rows.map(&:acct), 'skipped' => skipped }
    rescue Error, CSV::MalformedCSVError, SystemCallError => e
      { 'status' => 'error', 'message' => e.message }
    end

    # 1行ずつフォローする(フォロー済みなら設定だけを変える)。1行ごとに progress に途中経過を渡す
    def run(progress = ->(_text) {})
      return { 'status' => 'no_account' } unless actor

      counts = Hash.new(0)
      all = rows
      all.each_with_index do |row, index|
        outcome, detail = follow(row)
        counts[outcome] += 1
        progress.call("(#{index + 1}/#{all.size}) #{row.acct} #{detail}")
        sleep PAUSE if outcome == 'followed' && index < all.size - 1
      end
      { 'status' => 'ok', 'followed' => counts['followed'], 'updated' => counts['updated'], 'failed' => counts['failed'],
        'skipped' => skipped }
    rescue Error, CSV::MalformedCSVError, SystemCallError => e
      { 'status' => 'error', 'message' => e.message }
    end

    private

    attr_reader :path, :actor

    def follow(row)
      result = FollowInteractor.follow(actor, row.acct, row.options)
      return ['failed', "✗ #{result.error}"] unless result.success?

      result.follow.previously_new_record? ? ['followed', '✓ フォローしました'] : ['updated', '✓ フォロー済み(設定を反映しました)']
    end

    def following?(acct)
      username, domain = acct.split('@', 2)
      target = Actor.where('LOWER(username) = ? AND LOWER(domain) = ?', username.to_s.downcase, domain.to_s.downcase).first
      target.present? && Follow.exists?(actor: actor, target_actor: target)
    end

    # 読み飛ばした行の数(自分自身・アドレスの形でないもの)
    def skipped
      rows
      @skipped
    end

    def rows
      @rows ||= begin
        raise Error, 'CSVファイルが大きすぎます' if File.size(path) > FILE_SIZE_LIMIT

        @skipped = 0
        records = read_records
        raise Error, "行が多すぎます(#{ROWS_LIMIT}行まで)" if records.size > ROWS_LIMIT

        records.filter_map { |record| to_row(record) }.uniq(&:acct)
      end
    end

    def read_records
      table = CSV.read(path, encoding: 'bom|utf-8', skip_blanks: true, headers: true)
      return table.map(&:to_h) if table.headers.first == HEADERS.first

      # 見出しが無ければ、1行目からアドレスとして読む(Mastodon の default_csv_headers と同じ)
      CSV.read(path, encoding: 'bom|utf-8', skip_blanks: true).map { |fields| { HEADERS.first => fields.first } }
    end

    def to_row(record)
      acct = record[HEADERS.first].to_s.strip.delete_prefix('@')
      return skip unless acct.match?(/\A[^@\s]+@[^@\s]+\z/)
      return skip if acct.casecmp?("#{actor.username}@#{Rails.application.config.activitypub.domain}")

      Row.new(acct: acct, options: options(record))
    end

    def skip
      @skipped += 1
      nil
    end

    # 空の欄は渡さない(フォローの設定は、既定のまま、または今のまま)
    def options(record)
      {
        show_reblogs: boolean(record['Show boosts']),
        notify: boolean(record['Notify on new posts']),
        languages: languages(record['Languages'])
      }.compact
    end

    def boolean(value)
      ActiveModel::Type::Boolean.new.cast(value.to_s.strip.downcase.presence)
    end

    # 「ja, en」のような、言語のコードを「,」で区切った欄
    def languages(value)
      value.to_s.split(',').map(&:strip).reject(&:empty?).presence
    end
  end
end
