# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('lib/letter_manager/operations').to_s

# 管理ツールが Rails の中で行うアカウントの操作
RSpec.describe LetterManager::Accounts do
  def operation(name, params = {})
    LetterManager::Operations.call(name, params)
  end

  describe 'creating the account' do
    let(:params) { { 'username' => 'quietowl', 'password' => 'correct-horse-battery', 'display_name' => 'Quiet Owl', 'note' => '' } }

    it 'creates the account of this server when there is none' do
      result = operation('create_account', params)

      expect(result['status']).to eq('created')
      actor = Actor.local.find_by!(username: 'quietowl')
      expect(actor.authenticate('correct-horse-battery')).to be_truthy
      expect(result['account']).to include('username' => 'quietowl', 'ap_id' => actor.ap_id)
    end

    it 'does not create a second account of this server' do
      existing = create(:actor, username: 'firstowl')

      result = operation('create_account', params)

      expect(result).to include('status' => 'limit')
      expect(result['account']).to include('username' => 'firstowl', 'id' => existing.id)
      expect(Actor.local.pluck(:username)).to eq(['firstowl'])
    end

    it 'ignores accounts of other servers' do
      create(:actor, :remote, username: 'quietowl')

      expect(operation('create_account', params)['status']).to eq('created')
    end

    it 'reports why the account could not be saved' do
      result = operation('create_account', params.merge('password' => 'short'))

      expect(result['status']).to eq('invalid')
      expect(result['errors'].join).to include('Password')
      expect(Actor.local).to be_empty
    end
  end

  describe 'changing the password' do
    let!(:actor) { create(:actor, username: 'quietowl', password: 'old-password-1') }

    it 'changes the password and ends the web logins' do
      WebSession.activate(actor)

      expect(operation('change_password', 'username' => 'quietowl', 'password' => 'new-password-2')).to eq('status' => 'changed')
      expect(actor.reload.authenticate('new-password-2')).to be_truthy
      expect(actor.web_sessions).to be_empty
    end

    it 'does not change the password of an account of another server' do
      create(:actor, :remote, username: 'remoteowl')

      expect(operation('change_password', 'username' => 'remoteowl', 'password' => 'new-password-2')).to eq('status' => 'not_found')
    end
  end

  describe 'the access token for the API' do
    let!(:actor) { create(:actor, username: 'quietowl') }

    it 'creates a token that can be used for the account, and returns the same token next time' do
      first = operation('oauth_token', 'username' => 'quietowl')
      second = operation('oauth_token', 'username' => 'quietowl')

      token = Doorkeeper::AccessToken.find_by!(token: first['token'])
      expect(first['status']).to eq('created')
      expect(token.resource_owner_id).to eq(actor.id)
      expect(token.scopes.to_a).to contain_exactly('read', 'write', 'follow', 'push')
      expect(second).to include('status' => 'exists', 'token' => first['token'])
    end

    it 'makes a new token after the old one was revoked' do
      first = operation('oauth_token', 'username' => 'quietowl')
      expect(operation('revoke_access', 'username' => 'quietowl')).to eq('status' => 'revoked', 'count' => 1)

      second = operation('oauth_token', 'username' => 'quietowl')

      expect(second['status']).to eq('created')
      expect(second['token']).not_to eq(first['token'])
    end

    it 'lists the accounts of this server when the name is wrong' do
      result = operation('oauth_token', 'username' => 'nobody')

      expect(result['status']).to eq('not_found')
      expect(result['accounts'].pluck('username')).to eq(['quietowl'])
    end
  end

  it 'refuses an operation it does not know' do
    expect { operation('switch_domain') }.to raise_error(ArgumentError, /unknown operation/)
  end
end
