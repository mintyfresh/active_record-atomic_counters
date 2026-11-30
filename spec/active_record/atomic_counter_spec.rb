# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActiveRecord::AtomicCounter do
  let(:post) { create(:post, views_count: 10, updated_at: 1.day.ago) }

  describe '#atomic_increment' do
    subject(:atomic_increment) { post.atomic_increment(:views_count, 5) }

    it 'increments the counter in the database and returns its new value', :aggregate_failures do
      expect(atomic_increment).to eq(15)
      expect(post.reload.views_count).to eq(15)
    end

    it 'increments by 1 by default' do
      expect(post.atomic_increment(:views_count)).to eq(11)
    end

    it 'assigns the new value without leaving it changed' do
      atomic_increment

      expect(post).to have_attributes(views_count: 15, views_count_changed?: false)
    end

    it 'increments the value in the database, rather than the value of the record' do
      Post.where(id: post.id).update_all(views_count: 100) # rubocop:disable Rails/SkipsModelValidations

      expect(atomic_increment).to eq(105)
    end

    it 'increments from the value in the database, discarding unsaved changes to the counter', :aggregate_failures do
      post.views_count = 50

      expect(atomic_increment).to eq(15)
      expect(post).not_to be_views_count_changed
    end

    it 'leaves unsaved changes to other attributes as they were', :aggregate_failures do
      post.title = 'Changed'
      atomic_increment

      expect(post).to have_attributes(title: 'Changed', title_changed?: true)
      expect(post.reload.title).not_to eq('Changed')
    end

    describe 'saved changes' do
      it 'records the change to the counter, as a save would', :aggregate_failures do
        atomic_increment

        expect(post).to be_saved_change_to_views_count
        expect(post.saved_change_to_views_count).to eq([10, 15])
        expect(post.previous_changes).to include('views_count' => [10, 15])
      end

      it 'records the change from the value in the database' do
        Post.where(id: post.id).update_all(views_count: 100) # rubocop:disable Rails/SkipsModelValidations
        atomic_increment

        expect(post.saved_change_to_views_count).to eq([100, 105])
      end

      it 'records the changes to the touched attributes' do
        previous_updated_at = post.updated_at
        post.atomic_increment(:views_count, touch: :viewed_at)

        expect(post.saved_changes).to include(
          'updated_at' => [previous_updated_at, post.updated_at],
          'viewed_at'  => [nil, post.viewed_at]
        )
      end

      it 'does not record changes to the timestamps with touch: false' do
        post.atomic_increment(:views_count, touch: false)

        expect(post.saved_changes.keys).to eq(%w[views_count])
      end

      it 'does not record unsaved changes to other attributes, which are left unsaved', :aggregate_failures do
        post.title = 'Changed'
        atomic_increment

        expect(post).not_to be_saved_change_to_title
        expect(post.changes.keys).to eq(%w[title])
      end

      it 'replaces the changes of a previous save' do
        post.update!(title: 'Changed')
        atomic_increment

        expect(post).not_to be_saved_change_to_title
      end

      it 'records the changes of a later save instead' do
        atomic_increment
        post.update!(title: 'Changed')

        expect(post.saved_changes.keys).to contain_exactly('title', 'updated_at')
      end
    end

    it 'increments concurrent copies of the record without losing updates', :aggregate_failures do
      copy = Post.find(post.id)

      expect(post.atomic_increment(:views_count)).to eq(11)
      expect(copy.atomic_increment(:views_count)).to eq(12)
      expect(post.reload.views_count).to eq(12)
    end

    it 'increments a NULL counter from 0' do
      expect(post.atomic_increment(:shares_count, 2)).to eq(2)
    end

    it 'increments decimal counters' do
      expect(post.atomic_increment(:score, BigDecimal('1.5'))).to eq(BigDecimal('1.5'))
    end

    it 'skips validations' do
      Post.where(id: post.id).update_all(title: '') # rubocop:disable Rails/SkipsModelValidations

      expect(post.atomic_increment(:views_count)).to eq(11)
    end

    describe 'touch' do
      it 'touches the timestamps of the record by default', :aggregate_failures do
        atomic_increment

        expect(post.reload.updated_at).to be_within(1.minute).of(Time.current)
      end

      it 'assigns the timestamps without leaving them changed', :aggregate_failures do
        atomic_increment

        expect(post.updated_at).to be_within(1.minute).of(Time.current)
        expect(post).not_to be_updated_at_changed
        expect(post.updated_at).to eq(post.reload.updated_at)
      end

      it 'does not touch the timestamps with touch: false', :aggregate_failures do
        post.atomic_increment(:views_count, touch: false)

        expect(post.updated_at).to be < 1.hour.ago
        expect(post.reload.updated_at).to be < 1.hour.ago
      end

      it 'touches the timestamps and the given attribute with a symbol' do
        post.atomic_increment(:views_count, touch: :viewed_at)

        expect(post.reload).to have_attributes(updated_at: be_within(1.minute).of(Time.current),
                                               viewed_at: be_within(1.minute).of(Time.current))
      end

      it 'touches the timestamps and the given attributes with an array' do
        post.atomic_increment(:views_count, touch: %i[viewed_at])

        expect(post).to have_attributes(viewed_at: be_within(1.minute).of(Time.current), viewed_at_changed?: false)
      end
    end

    context 'when the record no longer exists' do
      before(:each) { Post.where(id: post.id).delete_all }

      it 'raises an error' do
        expect { atomic_increment }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it 'leaves the attributes of the record as they were' do
        expect { atomic_increment rescue nil }.not_to(change { post.attributes }) # rubocop:disable Style/RescueModifier
      end
    end

    context 'with a new record' do
      let(:post) { build(:post, views_count: 10) }

      it 'increments the attribute without saving the record', :aggregate_failures do
        expect(atomic_increment).to eq(15)
        expect(post).to be_new_record
        expect(post).to be_views_count_changed
      end
    end

    context 'with a composite primary key' do
      let(:daily_view) { create(:post_daily_view, post:, views_count: 3) }
      let!(:other_daily_view) { create(:post_daily_view, post:, views_count: 3) }

      it 'increments the counter of the record', :aggregate_failures do
        expect(daily_view.atomic_increment(:views_count)).to eq(4)
        expect(daily_view.reload.views_count).to eq(4)
      end

      it 'only increments the record itself' do
        daily_view.atomic_increment(:views_count)

        expect(other_daily_view.reload.views_count).to eq(3)
      end
    end

    context 'with a default scope' do
      let(:model) do
        Class.new(Post) do
          def self.name = 'Post'

          default_scope { where(title: 'Unmatched') }
        end
      end

      it 'increments the record regardless of the scope' do
        expect(model.unscoped.find(post.id).atomic_increment(:views_count)).to eq(11)
      end
    end

    context 'with an unknown attribute' do
      it 'raises an error' do
        expect { post.atomic_increment(:unknown) }.to raise_error(ActiveModel::MissingAttributeError)
      end
    end
  end

  describe '#atomic_decrement' do
    it 'decrements the counter in the database and returns its new value', :aggregate_failures do
      expect(post.atomic_decrement(:views_count, 3)).to eq(7)
      expect(post.reload.views_count).to eq(7)
    end

    it 'decrements by 1 by default' do
      expect(post.atomic_decrement(:views_count)).to eq(9)
    end

    it 'passes touch through' do
      post.atomic_decrement(:views_count, touch: false)

      expect(post.reload.updated_at).to be < 1.hour.ago
    end

    context 'with a new record' do
      let(:post) { build(:post, views_count: 10) }

      it 'decrements the attribute without saving the record' do
        expect(post.atomic_decrement(:views_count, 3)).to eq(7)
      end
    end
  end

  describe 'models that do not include the module' do
    let(:model) do
      Class.new(ActiveRecord::Base) do # rubocop:disable Rails/ApplicationRecord
        self.table_name = 'posts'
      end
    end

    it 'does not provide atomic_increment' do
      expect(model.new).not_to respond_to(:atomic_increment)
    end
  end
end
