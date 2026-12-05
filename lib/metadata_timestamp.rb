require 'date'
require 'time'

# Serialize registry-owned timestamps independently of the JSON encoder.
module MetadataTimestamp
  def self.format(value)
    return if value.blank?

    time = case value
           when String then Time.zone.parse(value)
           when DateTime then value.to_time
           when Date then Time.zone.local(value.year, value.month, value.day)
           else value
           end
    time.getutc.iso8601
  end
end
