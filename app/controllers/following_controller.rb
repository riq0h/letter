# frozen_string_literal: true

class FollowingController < ApplicationController
  include FollowCollectionRendering

  def show
    render_follow_collection(:following)
  end
end
