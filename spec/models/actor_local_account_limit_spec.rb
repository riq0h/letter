# frozen_string_literal: true

require 'rails_helper'

# このサーバのアカウントは1つだけ。テストではアカウントをいくつも作るので確かめないため、本番として確かめる
RSpec.describe Actor do
  def as_production
    allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
  end

  def new_local_actor(username)
    described_class.new(username: username, password: 'correct-horse-battery', local: true)
  end

  it 'does not create a second account of this server' do
    as_production
    expect(new_local_actor('firstowl').save).to be(true)

    second = new_local_actor('secondowl')

    expect(second.save).to be(false)
    expect(second.errors[:local]).to be_present
  end

  it 'still saves the accounts that already exist, even when there are two' do
    first = create(:actor, username: 'firstowl')
    create(:actor, username: 'secondowl')
    as_production

    expect(first.update(display_name: 'First Owl')).to be(true)
  end

  it 'does not count the accounts of other servers' do
    create(:actor, :remote)
    as_production

    expect(new_local_actor('firstowl').save).to be(true)
  end
end
