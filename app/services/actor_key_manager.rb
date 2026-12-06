# frozen_string_literal: true

class ActorKeyManager
  def initialize(actor)
    @actor = actor
  end

  def private_key_object
    return nil if actor.private_key.blank?

    OpenSSL::PKey::RSA.new(actor.private_key)
  rescue OpenSSL::PKey::RSAError => e
    Rails.logger.error "Failed to parse private key for actor #{actor.id}: #{e.message}"
    nil
  end

  private

  attr_reader :actor
end
