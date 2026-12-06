# frozen_string_literal: true

require 'rails_helper'

# resolve_remote_account が受け付ける user@domain の表記
RSpec.describe Search::RemoteResolverService do
  let(:web_finger) { instance_double(WebFingerService, fetch_actor_data: nil) }

  before { allow(WebFingerService).to receive(:new).and_return(web_finger) }

  it 'looks up a handle on a Punycode domain' do
    described_class.new.resolve_remote_account('alice@xn--abc.example')

    expect(web_finger).to have_received(:fetch_actor_data).with('alice@xn--abc.example')
  end

  it 'looks up nothing for a username alone or plain text' do
    described_class.new.resolve_remote_account('alice')
    described_class.new.resolve_remote_account('hello alice@remote.example')

    expect(web_finger).not_to have_received(:fetch_actor_data)
  end
end
