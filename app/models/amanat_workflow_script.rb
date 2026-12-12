# frozen_string_literal: true

class AmanatWorkflowScript < ActiveRecord::Base
  MAX_SOURCE_BYTES = 60 * 1024

  validates :script_path, presence: true
  validate :validate_source

  private

  def validate_source
    if source.nil? || source.bytesize > MAX_SOURCE_BYTES
      errors.add(:source, 'حجم السكربت يتجاوز الحد المسموح.')
      return
    end

    RubyVM::InstructionSequence.compile(source, script_path)
  rescue SyntaxError => error
    errors.add(:source, error.message)
  end
end
