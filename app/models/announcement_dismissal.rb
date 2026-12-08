# frozen_string_literal: true

# アカウントが既読にしたお知らせ(MastodonのAnnouncementMuteと同じ)
class AnnouncementDismissal < ApplicationRecord
  belongs_to :announcement
  belongs_to :actor
end
