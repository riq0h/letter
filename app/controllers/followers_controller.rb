# frozen_string_literal: true

class FollowersController < ApplicationController
  include FollowCollectionRendering

  def show
    render_follow_collection(:followers)
  end
end
