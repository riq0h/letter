# frozen_string_literal: true

require 'rails_helper'

# クライアントに知らせる上限(instance の configuration)と、入力を受け付ける上限
RSpec.describe 'Input limits', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true, password: 'correct-horse-battery') }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Client', redirect_uri: 'https://app.example/callback', confidential: false)
  end
  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: owner.id, application: application, scopes: 'read write',
                                    expires_in: 2.hours)
  end
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:json_headers) { headers.merge('Content-Type' => 'application/json') }

  describe 'the configuration of the instance' do
    it 'tells clients the limits of the profile and of media descriptions in /api/v2/instance' do
      get '/api/v2/instance'

      configuration = response.parsed_body['configuration']
      expect(configuration['accounts']).to include('max_display_name_length' => 40, 'max_profile_fields' => 5,
                                                   'profile_field_name_limit' => 255, 'profile_field_value_limit' => 255)
      expect(configuration['media_attachments']).to include('description_limit' => 10_000)
    end

    it 'tells clients the same length of the display name in /api/v1/instance' do
      get '/api/v1/instance'

      expect(response.parsed_body.dig('configuration', 'accounts', 'max_display_name_length')).to eq(40)
    end
  end

  describe 'the description of an attachment' do
    let(:image) { fixture_file_upload(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png') }

    it 'accepts a description of 10,000 characters with an upload' do
      post '/api/v2/media', params: { file: image, description: 'a' * 10_000 }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['description'].length).to eq(10_000)
    end

    it 'refuses an upload with a longer description and stores no file' do
      expect do
        post '/api/v2/media', params: { file: image, description: 'a' * 10_001 }, headers: headers
      end.not_to change(ActiveStorage::Blob, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.media_attachments).to be_empty
      expect(response.parsed_body['error']).to eq('Validation failed: Description is too long (maximum is 10000 characters)')
    end

    it 'refuses a longer description for an attachment that is not posted yet' do
      media = create(:media_attachment, actor: owner, description: 'A cat')

      put "/api/v1/media/#{media.id}", params: { description: 'a' * 10_001 }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(media.reload.description).to eq('A cat')
    end

    it 'refuses an edit of a status that gives its attachment a longer description' do
      status = create(:activity_pub_object, actor: owner, local: true, visibility: 'public', content: 'Photo')
      media = create(:media_attachment, actor: owner, object: status, description: 'A cat')

      put "/api/v1/statuses/#{status.id}",
          params: { status: 'Photo, edited', media_ids: [media.id],
                    media_attributes: [{ id: media.id, description: 'a' * 10_001 }] },
          headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(media.reload.description).to eq('A cat')
      expect(status.reload.content).not_to include('edited')
    end
  end

  describe 'profile fields sent by a client' do
    def update_fields(fields)
      patch '/api/v1/accounts/update_credentials', params: { fields_attributes: fields }.to_json, headers: json_headers
    end

    def stored_fields
      JSON.parse(owner.reload.fields.presence || '[]')
    end

    it 'saves five fields' do
      update_fields(Array.new(5) { |index| { name: "Label #{index}", value: "Value #{index}" } })

      expect(response).to have_http_status(:ok)
      expect(stored_fields.pluck('name')).to eq(['Label 0', 'Label 1', 'Label 2', 'Label 3', 'Label 4'])
    end

    it 'refuses six fields and keeps the ones it had' do
      owner.update!(fields: [{ 'name' => 'Site', 'value' => 'https://site.example' }].to_json)

      update_fields(Array.new(6) { |index| { name: "Label #{index}", value: "Value #{index}" } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to eq('Validation failed: Fields is too long (maximum is 5 characters)')
      expect(stored_fields).to eq([{ 'name' => 'Site', 'value' => 'https://site.example' }])
    end

    it 'does not count the rows that are left empty' do
      update_fields(Array.new(5) { |index| { name: "Label #{index}", value: "Value #{index}" } } + [{ name: '', value: ' ' }])

      expect(response).to have_http_status(:ok)
      expect(stored_fields.size).to eq(5)
    end

    it 'cuts a name and a value at 255 characters' do
      update_fields([{ name: 'n' * 300, value: "#{'v' * 255}tail" }])

      expect(response).to have_http_status(:ok)
      expect(stored_fields).to eq([{ 'name' => 'n' * 255, 'value' => 'v' * 255 }])
      expect(response.parsed_body.dig('source', 'fields').first).to include('name' => 'n' * 255, 'value' => 'v' * 255)
    end
  end

  describe 'profile fields on the config page' do
    before { post '/login', params: { username: owner.username, password: 'correct-horse-battery' } }

    def submit(fields, **images)
      patch '/config', params: { config: { instance_name: 'letter' },
                                 actor: { display_name: 'Owner', fields: fields, **images } }
    end

    it 'refuses six fields and keeps the ones it had, without attaching the images sent with them' do
      owner.update!(fields: [{ 'name' => 'Site', 'value' => 'https://site.example' }].to_json)
      png = Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png')

      submit(Array.new(6) { |index| { name: "Label #{index}", value: "Value #{index}" } }, avatar: png)

      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(owner.reload.fields)).to eq([{ 'name' => 'Site', 'value' => 'https://site.example' }])
      expect(owner.avatar).not_to be_attached
    end

    it 'attaches an avatar sent with the profile' do
      png = Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/files/test_image.png'), 'image/png')

      submit([{ name: 'Site', value: 'https://site.example' }], avatar: png)

      expect(response).to redirect_to('/config')
      expect(owner.reload.avatar).to be_attached
    end

    it 'cuts a name and a value at 255 characters' do
      submit([{ name: 'n' * 300, value: 'v' * 300 }])

      expect(response).to redirect_to('/config')
      expect(JSON.parse(owner.reload.fields)).to eq([{ 'name' => 'n' * 255, 'value' => 'v' * 255 }])
    end

    it 'stops the input boxes at the same length' do
      get '/config'

      inputs = response.parsed_body.css('input[name^="actor[fields]"]')
      expect(inputs.pluck('maxlength').uniq).to eq(['255'])
    end
  end

  describe 'the title of a list' do
    it 'accepts 512 characters' do
      post '/api/v1/lists', params: { title: 'a' * 512 }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['title'].length).to eq(512)
    end

    it 'refuses more' do
      post '/api/v1/lists', params: { title: 'a' * 513 }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.lists).to be_empty
    end
  end

  describe 'the title and the keywords of a filter' do
    def create_filter(title:, keyword:)
      post '/api/v2/filters',
           params: { title: title, context: %w[home], keywords_attributes: [{ keyword: keyword }] }.to_json,
           headers: json_headers
    end

    it 'accepts a title of 512 characters and a keyword of 1,024 characters' do
      create_filter(title: 't' * 512, keyword: 'k' * 1024)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['title'].length).to eq(512)
      expect(response.parsed_body['keywords'].first['keyword'].length).to eq(1024)
    end

    it 'refuses a longer title' do
      create_filter(title: 't' * 513, keyword: 'spoiler')

      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.filters).to be_empty
    end

    it 'refuses a longer keyword and saves no part of the filter' do
      create_filter(title: 'Spoilers', keyword: 'k' * 1025)

      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.filters).to be_empty
    end
  end
end
