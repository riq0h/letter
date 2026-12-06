# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'
require Rails.root.join('lib/letter_manager/operations').to_s

RSpec.describe 'bin/letter_manager.rb' do # rubocop:disable RSpec/DescribeClass
  # スクリプトのメソッドは、素のオブジェクトに付けて呼ぶ
  let(:tool) do
    path = Rails.root.join('bin/letter_manager.rb').to_s
    Object.new.extend(Module.new { module_eval(File.read(path), path) })
  end
  let(:output) { +'' }
  let(:result_prefix) { '__LETTER_MANAGER_RESULT__ ' }

  before do
    allow($stdout).to receive(:write) { |*text| output << text.join }
  end

  # rails runner の代わりに、このプロセスで操作を行う。結果は子プロセスと同じく JSON を通して受け取る
  def run_operations_in_process
    allow(tool).to receive(:run_operation) do |name, params = {}|
      params = JSON.parse(JSON.generate(params))
      result = LetterManager::Operations.call(name, params, progress: ->(text) { output << "#{text}\n" })
      JSON.parse(JSON.generate(result))
    end
  end

  describe 'running an operation in Rails' do
    let(:status) { instance_double(Process::Status, exitstatus: 0) }
    # rails runner の標準出力(本番ではRailsのログ)と、ファイル記述子3(コードの $stdout)に書く内容
    let(:rails_log) { "ActivityPub configured for domain: letter.example\nVAPID keys configured for Web Push notifications\n" }
    let(:code_output) { "(1/1) alice@remote.example ✓\n#{result_prefix}{\"status\":\"ok\",\"followed\":1}\n" }
    let(:scripts) { [] }

    before do
      allow(Process).to receive(:spawn) do |_env, *argv, **options|
        # 一時ディレクトリの名前は毎回違うので、置き換えてから比べる
        scripts << File.read(argv.last).gsub(File.dirname(argv.last), 'TMPDIR')
        File.write(options[:out].first, rails_log)
        options[3].write(code_output)
        4242
      end
      allow(Process).to receive(:wait2).with(4242).and_return([4242, status])
    end

    it 'reads the result from the output of the code, apart from the log lines Rails prints at boot' do
      expect(tool.send(:run_operation, 'follow_import', 'path' => '/app/following_accounts.csv')).to eq('status' => 'ok', 'followed' => 1)
      expect(output).to include('(1/1) alice@remote.example ✓')
      expect(output).not_to include('VAPID keys configured')
    end

    it 'passes the values as data and runs the same code for any input' do
      tool.send(:run_operation, 'deletion_target', 'identifier' => "alice'; Actor.delete_all; '")
      tool.send(:run_operation, 'deletion_target', 'identifier' => 'bob')

      expect(scripts.uniq.size).to eq(1)
      expect(scripts.first).not_to include('alice')
    end

    context 'when Rails stops before the operation runs' do
      let(:status) { instance_double(Process::Status, exitstatus: 1) }
      let(:rails_log) { "VAPID keys configured for Web Push notifications\nActiveRecord::ConnectionNotEstablished: unable to open database file\n" }
      let(:code_output) { '' }

      it 'returns the reason with the end of the Rails log' do
        result = tool.send(:run_operation, 'status')

        expect(result['error']).to include('終了コード: 1')
        expect(result['log']).to include('unable to open database file')
      end
    end
  end

  describe 'creating the account' do
    before { run_operations_in_process }

    it 'does not offer to create a second account of this server' do
      create(:actor, username: 'quietowl')
      allow(tool).to receive(:safe_gets)

      tool.send(:create_account)

      expect(output).to include('すでにあります', 'quietowl', 'アカウントは1つだけ')
      expect(tool).not_to have_received(:safe_gets)
      expect(Actor.local.count).to eq(1)
    end

    it 'creates the account when there is none' do
      allow(tool).to receive(:safe_gets).and_return('quietowl', 'correct-horse-battery', 'correct-horse-battery', 'Quiet Owl', '', 'y')

      tool.send(:create_account)

      expect(output).to include('アカウントが正常に作成されました', "@quietowl@#{Rails.application.config.activitypub.domain}")
      expect(Actor.local.find_by!(username: 'quietowl').display_name).to eq('Quiet Owl')
    end
  end

  describe 'following the accounts of a CSV file' do
    let!(:owner) { create(:actor, username: 'quietowl') }
    let!(:alice) { create(:actor, :remote, username: 'alice') }

    before do
      run_operations_in_process
      stub_const('LetterManager::FollowImport::PAUSE', 0)
    end

    it 'follows with the account of this server after showing what it will do' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'following_accounts.csv')
        File.write(path, "Account address,Show boosts,Notify on new posts,Languages\nalice@remote.example.com,true,false,\n")
        allow(tool).to receive(:safe_gets).and_return(path, 'y')

        tool.send(:process_follow_csv)
      end

      expect(output).to include('新規フォロー対象: 1件', 'alice@remote.example.com', 'フォロー処理完了: フォロー 1件')
      expect(Follow.exists?(actor: owner, target_actor: alice)).to be(true)
    end
  end

  describe 'checking the state of the server' do
    before do
      run_operations_in_process
      allow(tool).to receive(:http_status).and_return('応答あり (200)')
    end

    it 'shows the databases, the job workers, the VAPID keys and the accounts' do
      create(:actor, username: 'quietowl')
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(nil)

      tool.send(:show_status)

      expect(output).to include('primary: 正常', 'queue: 正常', 'cache: 正常')
      expect(output).to include('動いているワーカー: 0', 'ジョブが処理されていません')
      expect(output).to include('VAPIDの鍵', '設定されていません')
      expect(output).to include('quietowl', '応答あり (200)')
    end
  end

  describe 'the menu' do
    it 'goes back to the menu when an action fails' do
      allow(tool).to receive(:run_operation).and_raise(Errno::ENOENT, 'bin/rails')

      expect { tool.send(:run_menu_action, :create_account) }.not_to raise_error
      expect(output).to include('エラーが発生しました', 'bin/rails')
    end
  end
end
