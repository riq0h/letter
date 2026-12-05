# frozen_string_literal: true

require 'rails_helper'

# 真偽値を部分インデックスの条件と同じ 1・0 で書き、INDEXED BY で部分インデックスを指定できること
RSpec.describe SqliteBooleanLiterals do
  it 'writes booleans as 1 and 0' do
    expect([ActiveRecord::Base.connection.quote(true), ActiveRecord::Base.connection.quote(false)]).to eq(%w[1 0])
    expect(ActivityPubObject.where(local: true, is_pinned_only: false).to_sql)
      .to include('"objects"."local" = 1').and include('"objects"."is_pinned_only" = 0')
  end

  it 'lets queries name the boolean partial indexes' do
    %w[idx_objects_local_id_desc idx_objects_local_published_at idx_objects_local_counts].each do |index|
      scope = ActivityPubObject.from(Arel.sql(%("objects" INDEXED BY "#{index}"))).where(local: true)
      expect { scope.to_a }.not_to raise_error, index
    end
    public_scope = ActivityPubObject.from(Arel.sql('"objects" INDEXED BY "idx_objects_public_id_desc"'))
                                    .where(visibility: 'public', is_pinned_only: false)
    expect { public_scope.to_a }.not_to raise_error
  end
end
