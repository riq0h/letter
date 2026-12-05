# frozen_string_literal: true

require 'rails_helper'

# 本文に書かれた、まだ知らない他サーバのアカウントを取りに行く(MastodonのProcessMentionsServiceと同じ)。
# 相手のサーバへの問い合わせ(Search::RemoteResolverService)は差し替える
RSpec.describe MentionAccountResolver do
  let(:author) { create(:actor, local: true) }
  let(:remote_resolver) { instance_double(Search::RemoteResolverService) }

  before { allow(Search::RemoteResolverService).to receive(:new).and_return(remote_resolver) }

  def remote_actor(name, domain)
    create(:actor, :remote, username: name, domain: domain, ap_id: "https://#{domain}/users/#{name}",
                            inbox_url: "https://#{domain}/users/#{name}/inbox")
  end

  def resolve(content)
    described_class.new(author).resolve(content)
  end

  it 'fetches an unknown account and returns it under the handle as written' do
    allow(remote_resolver).to receive(:resolve_remote_account).with('Ren@far.example') { remote_actor('ren', 'far.example') }

    resolved = resolve('Hello @Ren@FAR.example and again @ren@far.example')

    expect(resolved.keys).to eq(['ren@far.example'])
    expect(resolved['ren@far.example'].ap_id).to eq('https://far.example/users/ren')
    expect(remote_resolver).to have_received(:resolve_remote_account).once
  end

  it 'accepts an account under another name when its own server answers with the same account' do
    actor = remote_actor('ren', 'social.far.example')
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@far.example').and_return(actor)
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@social.far.example').and_return(actor)

    expect(resolve('Hello @ren@far.example')).to eq('ren@far.example' => actor)
  end

  it 'gives up on an account under another name that its own server does not confirm' do
    allow(Rails.logger).to receive(:warn)
    claimed = remote_actor('aoi', 'other.example')
    someone_else = remote_actor('aoi2', 'other.example')
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@far.example').and_return(claimed)
    allow(remote_resolver).to receive(:resolve_remote_account).with('aoi@other.example').and_return(nil, someone_else)

    expect(resolve('Hello @ren@far.example')).to eq({})
    expect(resolve('Hello @ren@far.example')).to eq({})
    expect(Rails.logger).to have_received(:warn).with(/other\.example does not confirm/).twice
  end

  it 'does not take an account name inside a URL for a mention' do
    allow(remote_resolver).to receive(:resolve_remote_account)

    expect(resolve('See https://misskey.example/@ren@far.example and www.misskey.example/@aoi@far.example')).to eq({})
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'does not fetch accounts it already knows, whatever the case of the handle' do
    remote_actor('Ren', 'far.example')
    allow(remote_resolver).to receive(:resolve_remote_account)

    expect(resolve('Hello @ren@FAR.example')).to eq({})
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'does not fetch local accounts' do
    allow(remote_resolver).to receive(:resolve_remote_account)

    expect(resolve("Hello @nobody and @nobody@#{Rails.application.config.activitypub.domain}")).to eq({})
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'does not fetch accounts on a server the author blocks' do
    create(:domain_block, actor: author, domain: 'far.example')
    allow(remote_resolver).to receive(:resolve_remote_account)

    expect(resolve('Hello @ren@far.example')).to eq({})
    expect(remote_resolver).not_to have_received(:resolve_remote_account)
  end

  it 'gives up on an account that cannot be fetched and goes on with the others' do
    allow(Rails.logger).to receive(:warn)
    allow(remote_resolver).to receive(:resolve_remote_account).with('gone@far.example').and_raise(Net::ReadTimeout)
    allow(remote_resolver).to receive(:resolve_remote_account).with('nobody@far.example').and_return(nil)
    allow(remote_resolver).to receive(:resolve_remote_account).with('ren@near.example') { remote_actor('ren', 'near.example') }

    resolved = resolve('@gone@far.example @nobody@far.example @ren@near.example')

    expect(resolved.keys).to eq(['ren@near.example'])
    expect(Rails.logger).to have_received(:warn).with(/Could not resolve mentioned account @nobody@far\.example/)
  end
end
