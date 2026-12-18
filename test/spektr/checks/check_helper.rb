module CheckHelper
  # Warnings of check for a controller, as [line, confidence] pairs.
  def controller_warnings(check, code, path: "app/controllers/pages_controller.rb")
    app = Spektr::App.new(checks: [check])
    app.controllers << Spektr::Targets::Controller.new(path, code)
    app.scan!
    app.warnings.map { |warning| [warning.location.start_line, warning.confidence] }.sort
  end
end
