module ChromeSessionReset
  def reset!
    super
  rescue Selenium::WebDriver::Error::InvalidArgumentError => error
    raise unless error.message.include?("* is not a valid URL")

    # Chrome 158 rejects Capybara 3.40's wildcard storage cleanup.
    # Closing the session clears browser state for every origin.
    quit
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeSessionReset)
