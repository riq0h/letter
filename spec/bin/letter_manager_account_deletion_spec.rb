# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('lib/letter_manager/operations').to_s

# 管理ツール(bin/letter_manager.rb)のアカウント削除(メニュー c)。
# 指定はユーザ名かID。このサーバのアカウントだけを、投稿や関係ごと消す
RSpec.describe 'bin/letter_manager.rb account deletion' do # rubocop:disable RSpec/DescribeClass
  # スクリプトのメソッドは、素のオブジェクトに付けて呼ぶ
  let(:tool) do
    path = Rails.root.join('bin/letter_manager.rb').to_s
    Object.new.extend(Module.new { module_eval(File.read(path), path) })
  end
  let(:sender) { instance_double(ActivitySender) }
  let(:account) { create(:actor, username: 'alice') }

  before do
    stub_const('LocalAccountDeletionService::PAUSE_BETWEEN_BATCHES', 0)
    allow(ActivitySender).to receive(:new).and_return(sender)
    allow(sender).to receive(:send_activity).and_return({ success: true, code: 202 })
    allow($stdout).to receive(:write)
    # rails runner の代わりに、このプロセスで操作を行う。結果は子プロセスと同じく JSON を通して受け取り、
    # 子プロセスの中と同じく、例外は理由にして返す
    allow(tool).to receive(:run_operation) do |name, params = {}|
      JSON.parse(JSON.generate(LetterManager::Operations.call(name, JSON.parse(JSON.generate(params)))))
    rescue StandardError => e
      { 'error' => "#{e.class}: #{e.message}" }
    end
    allow(tool).to receive(:safe_gets).and_return('yes', 'DELETE')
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

  it 'does not delete anything unless DELETE is typed' do
    account
    allow(tool).to receive(:safe_gets).and_return('yes', 'delete')

    expect(tool.send(:delete_account_by_identifier, 'alice')).to be false
    expect(Actor.exists?(account.id)).to be true
  end

  it 'reports a failure and keeps what is left, so that the deletion can be run again' do
    account
    allow(LocalAccountDeletionService).to receive(:new).and_raise(IOError, 'connection reset')

    expect(tool.send(:delete_account_by_identifier, 'alice')).to be false
    expect(Actor.exists?(account.id)).to be true
  end
end
