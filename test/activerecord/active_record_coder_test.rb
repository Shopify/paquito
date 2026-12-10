# frozen_string_literal: true

require "test_helper"

class PaquitoActiveRecordCodecTest < PaquitoTest
  def setup
    @codec = Paquito::ActiveRecordCoder
  end

  test "correctly encodes AR object with no associations" do
    shop = Shop.find_by!(name: "Snow Devil")

    encoded_value = @codec.dump(shop)
    recovered_value = @codec.load(encoded_value)
    assert_equal(shop, recovered_value)
  end

  test "correctly encodes AR object with associations" do
    shop = Shop.preload(:products, :domain, :owner, :current_features).find_by!(name: "Snow Devil")

    assert_equal(true, shop.association(:products).loaded?)              # has_many
    assert_equal(true, shop.association(:current_features).loaded?)      # has_many through
    assert_equal(true, shop.association(:owner).loaded?)                 # belongs_to
    assert_equal(true, shop.association(:domain).loaded?)                # has_one

    encoded_value = @codec.dump(shop)
    recovered_value = @codec.load(encoded_value)

    assert_equal(true, recovered_value.association(:products).loaded?)              # has_many
    assert_equal(true, recovered_value.association(:current_features).loaded?)      # has_many through
    assert_equal(true, recovered_value.association(:owner).loaded?)                 # belongs_to
    assert_equal(true, recovered_value.association(:domain).loaded?)                # has_one

    refute_empty shop.products
    assert_equal shop.products.first, recovered_value.products.first
  end

  test "encodes wether the record was persisted or not" do
    shop = Shop.find_by!(name: "Snow Devil")
    assert_predicate shop, :persisted?
    recovered_shop = @codec.load(@codec.dump(shop))
    assert_predicate recovered_shop, :persisted?

    new_shop = @codec.load([0, ["Shop", {}, true]])
    refute_predicate new_shop, :persisted?

    recovered_shop = @codec.load(@codec.dump(new_shop))
    refute_predicate recovered_shop, :persisted?
  end

  test "format is stable across payload commits" do
    shop = Shop.preload(:products).find_by!(name: "Snow Devil")

    recovered_shop = @codec.load(@codec.dump(shop))

    recovered_shop.save
    assert_equal(shop, recovered_shop)
    assert_equal(shop.products, recovered_shop.products)
  end

  test "raises ClassMissingError if class is not defined" do
    serial = [0, ["Foo", {}]]

    codec = @codec
    error = assert_raises(Paquito::ActiveRecordCoder::ClassMissingError) do
      codec.load(serial)
    end
    assert_equal "undefined class: Foo", error.message
  end

  test "raises AssociationMissingError if association is undefined" do
    serial = [
      [0, [[:foo, [[1, [[:shop, 0]]]]]]],
      ["Shop", {}],
      ["Product", {}],
    ]

    codec = @codec
    error = assert_raises(Paquito::ActiveRecordCoder::AssociationMissingError) do
      codec.load(serial)
    end
    assert_equal "undefined association: foo", error.message
  end

  test "raises ColumnsDigestMismatch if columns hash digest does not match" do
    shop = Shop.find_by!(name: "Snow Devil")

    hash_data = "id:INTEGER,name:varchar,settings:BLOB,owner_id:INTEGER"
    correct_hash = ::Digest::MD5.digest(hash_data).unpack1("s")
    serial = [
      [0],
      ["Shop", shop.attributes_for_database, false, correct_hash],
    ]

    assert_equal(shop, @codec.load(serial))

    incorrect_hash = 10
    serial = [
      [0],
      ["Shop", shop.attributes_for_database, false, incorrect_hash],
    ]
    error = assert_raises(Paquito::ActiveRecordCoder::ColumnsDigestMismatch) do
      @codec.load(serial)
    end
    assert_equal(
      "\"#{incorrect_hash}\" does not match the expected digest of \"#{correct_hash}\"",
      error.message,
    )
  end

  test ".dump reuses the digest while the columns are unchanged" do
    shop = Shop.find_by!(name: "Snow Devil")
    payload = @codec.dump(shop)

    Digest::MD5.stub(:digest, ->(*) { flunk("The columns digest was recalculated") }) do
      assert_equal(payload, @codec.dump(shop))
      assert_equal(shop, @codec.load(payload))
    end
  end

  test ".load rejects a previous digest after the model ignores a column" do
    original_ignored_columns = Shop.ignored_columns
    shop = Shop.find_by!(name: "Snow Devil")
    payload = @codec.dump(shop)

    Shop.ignored_columns = ["settings"]

    assert_raises(Paquito::ActiveRecordCoder::ColumnsDigestMismatch) do
      @codec.load(payload)
    end

    current_shop = Shop.find(shop.id)
    current_payload = @codec.dump(current_shop)
    refute_equal(payload.fetch(1).fetch(3), current_payload.fetch(1).fetch(3))
    assert_equal(current_shop, @codec.load(current_payload))
  ensure
    Shop.ignored_columns = original_ignored_columns
  end

  if defined?(ActiveRecord::ModelSchema::SchemaContext)
    test ".dump and .load accept a frozen schema context before the first digest" do
      Shop.reset_column_information
      shop = Shop.find_by!(name: "Snow Devil")
      context = Shop.schema_context.freeze
      assert_predicate(context, :frozen?)

      payload = @codec.dump(shop)

      assert_equal(@codec.columns_digest(Shop), payload.fetch(1).fetch(3))
      assert_equal(shop, @codec.load(payload))
      assert_same(context, Shop.schema_context)
    ensure
      Shop.reset_column_information
    end

    test ".dump accepts a frozen schema context with direct columns" do
      shop = Shop.find_by!(name: "Snow Devil")
      expected_digest = @codec.columns_digest(Shop)
      context = Struct.new(:columns_hash).new(Shop.columns_hash).freeze

      payload = Shop.stub(:schema_context, context) { @codec.dump(shop) }

      assert_equal(expected_digest, payload.fetch(1).fetch(3))
      assert_equal(shop, @codec.load(payload))
    end

    test ".dump and .load use the selected schema context after each switch" do
      shop = Shop.find_by!(name: "Snow Devil")
      payload = @codec.dump(shop)
      alternate_model = Class.new(ActiveRecord::Base)
      alternate_model.table_name = "shops"
      alternate_model.ignored_columns = ["settings"]
      alternate_digest = @codec.columns_digest(alternate_model)
      alternate_context = alternate_model.schema_context

      Shop.stub(:schema_context, alternate_context) do
        alternate_payload = @codec.dump(shop)

        assert_equal(alternate_digest, alternate_payload.fetch(1).fetch(3))
        refute_equal(payload.fetch(1).fetch(3), alternate_payload.fetch(1).fetch(3))
        assert_equal(shop, @codec.load(alternate_payload))
        assert_raises(Paquito::ActiveRecordCoder::ColumnsDigestMismatch) do
          @codec.load(payload)
        end
      end

      assert_equal(payload, @codec.dump(shop))
      assert_equal(shop, @codec.load(payload))
    end
  end

  test "works with json column with symbol keys assigned" do
    extension = Extension.new(executable: { a: "b" })
    codec_reloaded = @codec.load(@codec.dump(extension))

    assert_equal({ "a" => "b" }, codec_reloaded.attributes["executable"])
  end
end
