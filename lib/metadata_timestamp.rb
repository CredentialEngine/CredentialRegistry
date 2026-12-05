require 'time'

# Serialize registry-owned timestamps independently of the JSON encoder.
module MetadataTimestamp
  def self.format(value)
    return if value.blank?

    time = value.is_a?(String) ? Time.zone.parse(value) : value
    time.getutc.iso8601
  end
end
