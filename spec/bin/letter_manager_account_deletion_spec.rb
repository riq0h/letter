# frozen_string_literal: true

require 'rails_helper'

# 管理ツール(bin/letter_manager.rb)のアカウント削除(メニュー g、アカウントの入れ替え)。
# 指定はユーザ名かID。このサーバのアカウントだけを、投稿や関係ごと消す
RSpec.describe 'bin/letter_manager.rb account deletion' do # rubocop:disable RSpec/DescribeClass
  # スクリプトのメソッドは、素のオブジェクトに付けて呼ぶ
  let(:tool) do
    path = Rails.root.join('bin/letter_manager.rb').to_s
    Object.new.extend(Module.new { module_eval(File.read(path), path) })
  end
  let(:sender) { instance_double(ActivitySender) }
  let(:account) { create(:actor, username: 'alice') }
  let(:codes) { [] }
  # rails runner の出力で、結果の前に出る行(本番では起動時のログが標準出力に出る)
  let(:startup_log) { '' }

  before do
    stub_const('LocalAccountDeletionService::PAUSE_BETWEEN_BATCHES', 0)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
    allow($stdout).to receive(:write)
    allow(tool).to receive(:run_rails_command_with_params) { |code, params| run_in_process(code, params) }
    allow(tool).to receive(:run_rails_command) { |code| run_in_process(code) }
    allow(tool).to receive(:safe_gets).and_return('yes', 'DELETE')
    allow(tool).to receive(:gets).and_return("DELETE\n")
  end

  # rails runner の代わりに、管理ツールが作ったコードをこのプロセスで動かし、出力を返す。
  # コードの中の exit は、runner と同じく、そのコードの実行を終えるだけにする
  def run_in_process(code, params = nil)
    codes << code
    holder = Module.new
    holder.const_set(:PARAMS, JSON.parse(JSON.dump(params))) if params
    original = $stdout
    $stdout = StringIO.new
    begin
      holder.module_eval(code)
    rescue SystemExit
      nil
    end
    "#{startup_log}#{$stdout.string}"
  ensure
    $stdout = original
  end

  it 'deletes an account whose posts have hashtags and mentions, with its posts' do
    post = create(:activity_pub_object, actor: account)
    ObjectTag.create!(object: post, tag: create(:tag, name: 'ruby'))
    Mention.create!(object: post, actor: create(:actor, :remote))
    create(:media_attachment, actor: account, object: post)
    create(:favourite, actor: create(:actor, :remote), object: post)

    expect(tool.send(:delete_account_by_identifier, 'alice')).to be true
    expect(Actor.exists?(account.id)).to be false
    expect(ActivityPubObject.exists?(post.id)).to be false
  end

  it 'does not delete an account of another server given by its ID' do
    remote = create(:actor, :remote)

    expect(tool.send(:delete_account_by_identifier, remote.id.to_s)).to be false
    expect(Actor.exists?(remote.id)).to be true
  end

  it 'reads digits as a username before reading them as an ID' do
    digits = create(:actor, username: account.id.to_s)

    expect(tool.send(:delete_account_by_identifier, account.id.to_s)).to be true
    expect(Actor.exists?(digits.id)).to be false
    expect(Actor.exists?(account.id)).to be true
  end

  it 'passes what was typed as a value, never inside the code' do
    account
    typed = "alice' || 'x"

    expect(tool.send(:delete_account_by_identifier, typed)).to be false
    expect(codes).not_to be_empty
    expect(codes.join).not_to include(typed)
    expect(Actor.exists?(account.id)).to be true
  end

  it 'deletes the account chosen by its number when replacing an account' do
    account

    expect(tool.send(:delete_account_by_number, 1)).to be true
    expect(Actor.exists?(account.id)).to be false
  end

  it 'reports a failure and keeps what is left, so that the deletion can be run again' do
    account
    allow(LocalAccountDeletionService).to receive(:new).and_raise(IOError, 'connection reset')

    expect(tool.send(:delete_account_by_identifier, 'alice')).to be false
    expect(Actor.exists?(account.id)).to be true
  end

  # 結果は目印の付いた行で読むので、先に別の行が出ても取り違えない
  context 'when Rails prints log lines before the result' do
    let(:startup_log) { "ActivityPub configured for domain: letter.example\nVAPID keys configured for Web Push notifications\n" }

    it 'still finds the account and deletes it' do
      account

      expect(tool.send(:delete_account_by_identifier, 'alice')).to be true
      expect(Actor.exists?(account.id)).to be false
    end

    it 'still deletes the account chosen by its number' do
      account

      expect(tool.send(:delete_account_by_number, 1)).to be true
      expect(Actor.exists?(account.id)).to be false
    end
  end
end
