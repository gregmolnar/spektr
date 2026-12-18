require "test_helper"
require_relative "check_helper"

class TemplateInjectionTest < Minitest::Test
  include CheckHelper

  def test_user_supplied_templates
    code = <<~'RUBY'
      class PagesController < ApplicationController
        def preview
          render inline: params[:template]
          render inline: "<h1>#{params[:title]}</h1>"
          ERB.new(params[:template]).result(binding)
          Erubi::Engine.new(params[:template]).src
          Haml::Template.new { params[:template] }
          render plain: params[:template]
        end
      end
    RUBY
    assert_equal [[3, :high], [4, :high], [5, :high], [6, :high]],
      controller_warnings(Spektr::Checks::TemplateInjection, code)
  end

  def test_templates_with_user_supplied_locals_are_safe
    code = <<~'RUBY'
      class PagesController < ApplicationController
        def preview
          render inline: "<h1><%= title %></h1>", locals: { title: params[:title] }
          ERB.new(File.read("app/templates/preview.erb")).result_with_hash(title: params[:title])
        end
      end
    RUBY
    assert_equal [], controller_warnings(Spektr::Checks::TemplateInjection, code)
  end
end
