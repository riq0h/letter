# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'
require Rails.root.join('lib/letter_manager/operations').to_s

# 管理ツール(bin/letter_manager.rb)が秘密の値をほかのユーザから読める形で扱わないこと
RSpec.describe 'bin/letter_manager.rb' do # rubocop:disable RSpec/DescribeClass
  include VapidKeyHelper

  let(:tool) do
    path = Rails.root.join('bin/letter_manager.rb').to_s
    Object.new.extend(Module.new { module_eval(File.read(path), path) })
  end
  let(:status) { instance_double(Process::Status, exitstatus: 0) }

  around do |example|
    Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
  end

  before do
    allow($stdout).to receive(:write)
    allow(tool).to receive(:`).and_raise('the shell must not be used')
  end

  def write_env(content)
    File.write('.env', content)
  end

  describe 'running code in Rails' do
    let(:calls) { [] }

    before do
      write_env(%(ACTIVITYPUB_DOMAIN=letter.example\nR2_SECRET_ACCESS_KEY="s3cret value $x"\n# comment\nRAILS_ENV=production\n))
      allow(Process).to receive(:spawn) do |env, *argv, **options|
        dir = File.dirname(argv.last)
        calls << { env: env, argv: argv, options: options, dir: dir, dir_mode: File.stat(dir).mode & 0o777,
                   files: Dir.children(dir).index_with { |name| File.read(File.join(dir, name)) },
                   modes: Dir.children(dir).map { |name| File.stat(File.join(dir, name)).mode & 0o777 } }
        options[3].write("__LETTER_MANAGER_RESULT__ {\"exists\":true}\n")
        4242
      end
      allow(Process).to receive(:wait2).and_return([4242, status])
    end

    it 'passes the values of .env as the environment, not on the command line' do
      tool.send(:run_rails_command, 'puts 1')

      call = calls.first
      expect(call[:env]).to include('ACTIVITYPUB_DOMAIN' => 'letter.example', 'R2_SECRET_ACCESS_KEY' => 's3cret value $x',
                                    'RAILS_ENV' => 'production')
      expect(call[:argv].first(2)).to eq(%w[bin/rails runner])
      expect(call[:argv].join(' ')).not_to include('s3cret')
    end

    it 'keeps the script and the parameters in a private directory and removes them afterwards' do
      tool.send(:run_operation, 'change_password', 'username' => 'owner', 'password' => 'correct-horse-battery')

      call = calls.first
      expect(call[:dir_mode]).to eq(0o700)
      expect(call[:modes]).to all(eq(0o600))
      expect(call[:files]['params.json']).to include('correct-horse-battery')
      expect(call[:files]['script.rb']).not_to include('correct-horse-battery')
      expect(Dir.exist?(call[:dir])).to be(false)
    end

    it 'does not put the user name into the code' do
      expect(tool.send(:local_actor_exists?, "x') || system('id') || ('")).to be(true)

      call = calls.first
      expect(call[:files]['script.rb']).not_to include('system')
      expect(JSON.parse(call[:files]['params.json'])).to eq('name' => 'account_exists', 'params' => { 'username' => "x') || system('id') || ('" })
    end

    it 'uses the environment it was given when .env cannot be read' do
      skip 'rootはどのファイルも読める' if Process.uid.zero?

      File.chmod(0o000, '.env')
      allow(ENV).to receive(:to_h).and_return('ACTIVITYPUB_DOMAIN' => 'from-env.example')

      expect(tool.send(:load_env_vars)).to eq('ACTIVITYPUB_DOMAIN' => 'from-env.example')
    end
  end

  describe 'changing the password' do
    it 'asks for at least 8 characters, like the account itself' do
      allow(tool).to receive(:local_actor_exists?).and_return(true)
      allow(tool).to receive(:safe_gets).and_return('owner', 'seven77', nil)
      allow(tool).to receive(:print_error)

      tool.send(:change_password)

      expect(tool).to have_received(:print_error).with(/8文字以上/)
    end

    it 'offers to revoke the access tokens after the change' do
      allow(tool).to receive(:local_actor_exists?).and_return(true)
      allow(tool).to receive(:safe_gets).and_return('owner', 'correct-horse-battery', 'correct-horse-battery', 'y')
      names = []
      allow(tool).to receive(:run_operation) do |name, _params|
        names << name
        name == 'change_password' ? { 'status' => 'changed' } : { 'status' => 'revoked', 'count' => 3 }
      end
      allow(tool).to receive(:print_success)

      tool.send(:change_password)

      expect(names).to eq(%w[change_password revoke_access])
      expect(tool).to have_received(:print_success).with(/3件のアクセストークンを失効/)
    end

    it 'leaves the tokens when the answer is no' do
      allow(tool).to receive_messages(local_actor_exists?: true, run_operation: { 'status' => 'changed' })
      allow(tool).to receive(:safe_gets).and_return('owner', 'correct-horse-battery', 'correct-horse-battery', 'n')

      tool.send(:change_password)

      expect(tool).to have_received(:run_operation).once
    end
  end

  describe 'deleting an account' do
    it 'deletes an account that has logged in on the web' do
      actor = create(:actor, local: true)
      WebSession.activate(actor)
      allow(tool).to receive(:run_operation) do |name, params|
        LetterManager::Operations.call(name, JSON.parse(JSON.generate(params)))
      end

      expect(tool.send(:perform_account_deletion, actor.id)).to be(true)
      expect(Actor.exists?(actor.id)).to be(false)
      expect(WebSession.where(actor_id: actor.id)).to be_empty
    end
  end

  describe 'generating VAPID keys' do
    def generated_keys
      output = +''
      allow($stdout).to receive(:write) { |*text| output << text.join }
      tool.send(:generate_vapid_keys)
      output.scan(/^(VAPID_\w+)=(\S+)$/).to_h
    end

    it 'writes keys in the form the server reads' do
      keys = generated_keys
      private_key = OpenSSL::PKey::EC.new(Base64.decode64(keys.fetch('VAPID_PRIVATE_KEY')))
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('VAPID_PUBLIC_KEY').and_return(keys.fetch('VAPID_PUBLIC_KEY'))

      expect(private_key).to be_private
      expect(vapid_public_key).to eq(Base64.urlsafe_encode64(private_key.public_key.to_bn.to_s(2), padding: false))
    end

    it 'does not leave key files in /tmp' do
      before = Dir.glob('/tmp/vapid_*')

      generated_keys

      expect(Dir.glob('/tmp/vapid_*')).to eq(before)
    end

    it 'keeps the backup of .env readable only by its owner' do
      write_env("ACTIVITYPUB_DOMAIN=letter.example\nVAPID_PUBLIC_KEY=old\nVAPID_PRIVATE_KEY=old\n")
      allow(tool).to receive(:safe_gets).and_return('y')

      keys = generated_keys

      expect(File.stat('.env.backup').mode & 0o777).to eq(0o600)
      expect(File.read('.env.backup')).to include('VAPID_PRIVATE_KEY=old')
      expect(File.read('.env')).to include("VAPID_PRIVATE_KEY=#{keys.fetch('VAPID_PRIVATE_KEY')}")
    end
  end
end
