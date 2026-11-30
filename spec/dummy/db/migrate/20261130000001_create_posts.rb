# frozen_string_literal: true

class CreatePosts < ActiveRecord::Migration[8.1]
  def change
    create_table :posts do |t|
      t.string :title, null: false
      t.integer :views_count, null: false, default: 0
      t.integer :shares_count
      t.decimal :score, precision: 10, scale: 2, null: false, default: 0
      t.datetime :viewed_at
      t.timestamps
    end
  end
end
