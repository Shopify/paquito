# frozen_string_literal: true

module Paquito
  module ColumnsDigestCache
    extend ActiveSupport::Concern

    class_methods do
      def reload_schema_from_cache(*)
        super
        @paquito_columns_digest = nil
      end

      def paquito_columns_digest
        schema = respond_to?(:schema_context) ? schema_context : self
        columns = schema.respond_to?(:mapped_table) ? schema.mapped_table.columns_hash : schema.columns_hash
        cache = @paquito_columns_digest
        return cache[1] if cache && cache[0].equal?(columns)

        digest = Paquito::ActiveRecordCoder.columns_hash_digest(columns)
        @paquito_columns_digest = [columns, digest].freeze
        digest
      end
    end
  end
end
