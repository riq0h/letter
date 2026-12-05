# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OauthRedirectUriGuard do
  it 'treats the schemes as browsers do' do
    expect(described_class.forbidden_uri?('JavaScript:alert(1)')).to be(true)
    expect(described_class.forbidden_uri?(" \u0001java\tscript:alert(1)")).to be(true)
    expect(described_class.forbidden_uri?('data:text/html,x')).to be(true)
    expect(described_class.forbidden_uri?('VBScript:msgbox(1)')).to be(true)
    expect(described_class.forbidden_uri?('https://app.example/callback')).to be(false)
    expect(described_class.forbidden_uri?('org.example.app://callback')).to be(false)
    expect(described_class.forbidden_uri?(nil)).to be(false)
  end
end
