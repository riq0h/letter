# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'
require Rails.root.join('lib/letter_manager/operations').to_s

# 管理ツールの「CSVファイルからフォロー」。Mastodon のフォローの書き出しを読み、このサーバのアカウントでフォローする
RSpec.describe LetterManager::FollowImport do
  let!(:owner) { create(:actor, username: 'quietowl') }
  let!(:alice) { create(:actor, :remote, username: 'alice') }
  let!(:bob) { create(:actor, :remote, username: 'bob') }
  let(:dir) { Dir.mktmpdir('follow-import-spec') }
  let(:progress) { [] }

  before do
    stub_const('LetterManager::FollowImport::PAUSE', 0)
    # 知らない相手は WebFinger で探しに行くので、外へは問い合わせずに「見つからない」とする
    allow(WebFingerService).to receive(:new).and_return(instance_double(WebFingerService, fetch_actor_data: nil))
  end

  after { FileUtils.remove_entry(dir) }

  def csv(content)
    File.join(dir, 'following_accounts.csv').tap { |path| File.write(path, content) }
  end

  def import(path)
    LetterManager::Operations.call('follow_import', { 'path' => path }, progress: ->(text) { progress << text })
  end

  it 'follows the accounts with the settings written in the file, like Mastodon' do
    path = csv(<<~CSV)
      Account address,Show boosts,Notify on new posts,Languages
      @alice@remote.example.com,false,true,"ja, en"
      bob@remote.example.com,true,false,
    CSV

    expect(import(path)).to include('status' => 'ok', 'followed' => 2, 'updated' => 0, 'failed' => 0)

    alice_follow = Follow.find_by!(actor: owner, target_actor: alice)
    expect(alice_follow).to have_attributes(show_reblogs: false, notify: true, languages: %w[ja en], accepted: false)
    expect(Follow.find_by!(actor: owner, target_actor: bob)).to have_attributes(show_reblogs: true, notify: false, languages: nil)
    expect(progress).to contain_exactly(a_string_including('alice@remote.example.com'), a_string_including('bob@remote.example.com'))
  end

  it 'reads a file without the header line as a list of addresses' do
    path = csv("alice@remote.example.com\nbob@remote.example.com\n")

    expect(import(path)).to include('followed' => 2)
    expect(Follow.where(actor: owner).map(&:target_actor)).to contain_exactly(alice, bob)
  end

  it 'only changes the settings of accounts that are already followed' do
    existing = create(:follow, actor: owner, target_actor: bob, accepted: true, notify: false)
    path = csv("Account address,Show boosts,Notify on new posts,Languages\nbob@remote.example.com,true,true,\n")

    preview = LetterManager::Operations.call('follow_import_preview', { 'path' => path })
    expect(preview).to include('status' => 'ok', 'following' => ['bob@remote.example.com'], 'new' => [])

    expect(import(path)).to include('followed' => 0, 'updated' => 1)
    expect(Follow.where(actor: owner, target_actor: bob).count).to eq(1)
    expect(existing.reload.notify).to be(true)
  end

  it 'skips the account itself and lines that are not addresses, and goes on after an account that cannot be found' do
    path = csv(<<~CSV)
      Account address,Show boosts,Notify on new posts,Languages
      quietowl@test.example.com,true,false,
      not an address,true,false,
      nobody@unknown.example,true,false,
      alice@remote.example.com,true,false,
    CSV

    preview = LetterManager::Operations.call('follow_import_preview', { 'path' => path })
    expect(preview).to include('new' => ['nobody@unknown.example', 'alice@remote.example.com'], 'skipped' => 2)

    expect(import(path)).to include('followed' => 1, 'failed' => 1, 'skipped' => 2)
    expect(Follow.exists?(actor: owner, target_actor: alice)).to be(true)
    expect(progress.first).to include('nobody@unknown.example', '✗')
  end

  it 'follows an account written as a profile URL by fetching its ActivityPub document' do
    carol_uri = 'https://remote.example/users/carol'
    document = { 'id' => carol_uri, 'type' => 'Person', 'preferredUsername' => 'carol', 'inbox' => "#{carol_uri}/inbox",
                 'publicKey' => { 'id' => "#{carol_uri}#main-key", 'owner' => carol_uri, 'publicKeyPem' => 'PEM' } }
    allow(ActivityPubHttpClient).to receive(:fetch_verified).with('https://remote.example/@carol').and_return(document)
    path = csv("https://remote.example/@carol\n")

    expect(import(path)).to include('status' => 'ok', 'followed' => 1, 'failed' => 0, 'skipped' => 0)

    carol = Actor.find_by!(ap_id: carol_uri)
    expect(carol).to have_attributes(username: 'carol', domain: 'remote.example', local: false)
    expect(Follow.find_by!(actor: owner, target_actor: carol).accepted).to be(false)
  end

  it 'reports a file that cannot be read instead of failing' do
    result = LetterManager::Operations.call('follow_import_preview', { 'path' => File.join(dir, 'missing.csv') })

    expect(result['status']).to eq('error')
  end

  it 'reports that there is no account to follow with' do
    owner.destroy!
    path = csv("alice@remote.example.com\n")

    expect(import(path)).to eq('status' => 'no_account')
    expect(Follow.count).to eq(0)
  end
end
