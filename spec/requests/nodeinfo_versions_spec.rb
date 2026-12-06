# frozen_string_literal: true

require 'rails_helper'

# /nodeinfo/2.0 には2.0の形の文書を、/nodeinfo/2.1 には2.1の形の文書を返す
RSpec.describe 'NodeInfo documents', type: :request do
  before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

  it 'returns a 2.0 document at /nodeinfo/2.0' do
    get '/nodeinfo/2.0'

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['version']).to eq('2.0')
    expect(response.parsed_body['software'].keys).to contain_exactly('name', 'version')
  end

  it 'returns a 2.1 document with the repository at /nodeinfo/2.1' do
    get '/nodeinfo/2.1'

    expect(response.parsed_body['version']).to eq('2.1')
    expect(response.parsed_body['software']).to include('repository' => InstanceConfig::REPOSITORY_URL,
                                                        'homepage' => InstanceConfig::REPOSITORY_URL)
    expect(response.parsed_body['metadata']).to include('repositoryUrl' => InstanceConfig::REPOSITORY_URL)
  end

  it 'shows a new instance name right after the settings are saved' do
    get '/nodeinfo/2.1'
    get '/nodeinfo/2.0'

    InstanceConfig.bulk_update('instance_name' => 'Tea House')

    get '/nodeinfo/2.1'
    expect(response.parsed_body.dig('metadata', 'nodeName')).to eq('Tea House')
    get '/nodeinfo/2.0'
    expect(response.parsed_body.dig('metadata', 'nodeName')).to eq('Tea House')
  end
end
