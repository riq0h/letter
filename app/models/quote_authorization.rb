# frozen_string_literal: true

class QuoteAuthorization < ApplicationRecord
  belongs_to :actor
  belongs_to :quote_post

  validates :ap_id, presence: true, uniqueness: true
  validates :interacting_object_id, presence: true
  validates :interaction_target_id, presence: true

  # ActivityPub JSON-LD representation
  def to_activitypub
    {
      '@context' => [
        'https://www.w3.org/ns/activitystreams',
        {
          'QuoteAuthorization' => 'https://w3id.org/fep/044f#QuoteAuthorization',
          'gts' => 'https://gotosocial.org/ns#',
          'interactingObject' => {
            '@id' => 'gts:interactingObject',
            '@type' => '@id'
          },
          'interactionTarget' => {
            '@id' => 'gts:interactionTarget',
            '@type' => '@id'
          }
        }
      ],
      'type' => 'QuoteAuthorization',
      'id' => ap_id,
      'attributedTo' => actor.ap_id,
      'interactingObject' => interacting_object_id,
      'interactionTarget' => interaction_target_id
    }
  end
end
