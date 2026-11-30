# frozen_string_literal: true

class CreatePostDailyViews < ActiveRecord::Migration[8.1]
  def change
    create_table :post_daily_views, primary_key: %i[post_id date] do |t|
      t.belongs_to :post, null: false, foreign_key: true, index: false
      t.date :date, null: false
      t.integer :views_count, null: false, default: 0
      t.timestamps
    end
  end
end
