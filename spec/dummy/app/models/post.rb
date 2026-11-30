# frozen_string_literal: true

class Post < ApplicationRecord
  has_many :comments, dependent: :destroy, inverse_of: :post
  has_many :daily_views, class_name: 'PostDailyView', dependent: :destroy, inverse_of: :post

  validates :title, presence: true
end
