module Spektr
  # Which code renders each view, so instance variables and partial locals can
  # be followed into templates:
  #
  # * controller actions render `<controller path>/<action>`, or what they pass
  #   to `render :edit`, `render "posts/show"`, `render template:`/`action:`
  # * mailer methods render `<mailer path>/<method>`
  # * actions inherited from a parent controller render templates in the
  #   controller's view directory, or else in its parents' (and `application/`)
  # * layouts are rendered for the controllers using them: `layout "admin"`, the
  #   names a `layout :method` or `layout -> { ... }` returns, a layout named
  #   after the controller, or `application`
  # * ViewComponent templates (`app/components/x_component.html.erb`) are
  #   rendered by their component class
  # * templates without an action method (implicit actions) are rendered by
  #   the controller of their directory, and templates of gem controllers
  #   (`devise/sessions/new`, Administrate's views and field partials) by the
  #   app's subclasses of those controllers
  # * partial names may be interpolated (`render "events/#{event.action}"`):
  #   they match every partial of that shape
  # * Devise's own controllers and mailer render devise/ views; they inherit
  #   from the app's ApplicationController (config.parent_controller) and
  #   config.parent_mailer
  # * Kaminari's `paginate` renders kaminari/ partials
  # * `append_view_path "app/views/mailers"` makes app/views/mailers/x/y
  #   available as x/y
  # * partials are rendered by the views and controllers referencing them, with
  #   locals from `render "row", item: x`, `locals:`, `collection:`, `object:`
  #   and `render @posts`
  #
  # Classes inherit callbacks (and so instance variables) from their parent
  # classes and included concerns.
  class RenderGraph
    # definition: the method rendering the view, nil when any method may
    Context = Struct.new(:target, :definition)
    # A partial local: its name, the value passed and the target passing it.
    Local = Struct.new(:name, :value, :target)
    Render = Struct.new(:kind, :path, :call, :target, :locals)

    # The definition of a context rendering a template without an action
    # method: only callbacks run.
    IMPLICIT = :implicit

    # Controllers and mailers whose views are not looked up in a gem's
    # directory.
    FRAMEWORK_CLASSES = %w[
      ActionController::Base ActionController::API ActionMailer::Base ApplicationController ApplicationMailer
    ].freeze

    # Turbo Stream actions rendering a partial.
    TURBO_STREAM_ACTIONS = %i[append prepend replace update before after].freeze

    CALLBACKS = /\A(prepend_|append_|skip_)?(before|around|after)_action\z|\A(before|around|after)_(deliver|filter)\z/

    def initialize(app)
      @app = app
      @contexts = {}
      @renderer_views = {}
    end

    # Controller actions and mailer methods that render view, directly or
    # through layouts and partials.
    def contexts(view)
      @contexts[view] ||= begin
        views = [view, *renderer_views(view)]
        views.flat_map { |each_view| direct_contexts(each_view) }.uniq
      end
    end

    # Views rendering view as a partial, directly or transitively.
    def renderer_views(view, seen = {})
      return @renderer_views[view] if @renderer_views.key?(view)
      return [] if seen[view]

      seen[view] = true
      # partials, and templates rendered from views (nested layouts)
      result = renders.select { |render| %i[partial template].include?(render.kind) && renders_view?(render, view) }
                      .map(&:target).grep(Targets::View).uniq
      result = (result + result.flat_map { |renderer| renderer_views(renderer, seen) }).uniq - [view]
      @renderer_views[view] = result
    end

    # Values passed to partial view as the local name.
    def locals(view, name)
      renders.select { |render| %i[partial template].include?(render.kind) && renders_view?(render, view) }
             .flat_map(&:locals).select { |local| local.name == name }
    end

    # Instance variable assignments visible to code running in context: the
    # rendering method and the other non-action methods (callbacks) of its
    # class, and the methods of its parent classes and included concerns.
    def ivar_writes(context, name)
      klass = context.target
      action_definitions = actions(klass)
      own = klass.ivar_writes.select do |write|
        next false unless write.name == name

        definition = klass.def_at(write.start_offset)
        next callback_block?(klass, write.start_offset) unless definition

        context.definition.nil? || definition.equal?(context.definition) ||
          action_definitions.none? { |action| action.equal?(definition) }
      end.map { |write| [write, klass] }

      inherited = (ancestors(klass) + concerns(klass)).flat_map do |target|
        target.ivar_writes.select do |write|
          write.name == name && (target.def_at(write.start_offset) || callback_block?(target, write.start_offset))
        end.map { |write| [write, target] }
      end
      own + inherited
    end

    # before_action { @post = ... } in a class body, or in a concern's
    # included block.
    def callback_block?(target, offset)
      target.blocks_at(offset).any? { |call, _block| call && CALLBACKS.match?(call.name.to_s) }
    end

    # A class (controller, model, service, ...) defined in the app with the
    # given constant name.
    def class_named(name)
      name = name.to_s.delete_prefix('::')
      return by_name[name].first if by_name.key?(name)

      matches = class_targets.select { |target| target.definition_name.split('::').last == name.split('::').last }
      matches.first if matches.size == 1
    end

    def renderer_class?(target)
      renderer_classes.include?(target)
    end

    def action?(target, definition)
      actions(target).any? { |action| action.equal?(definition) }
    end

    def mailer?(target)
      return false unless target.respond_to?(:superclass_name)

      target.path.to_s.match?(%r{(\A|/)mailers/}) ||
        ancestors(target).any? { |ancestor| ancestor.superclass_name.to_s.end_with?('ActionMailer::Base') } ||
        target.superclass_name.to_s.end_with?('ActionMailer::Base')
    end

    def ancestors(target)
      result = []
      current = target
      while (parent = resolve(current.superclass_name, current.lexical_scope || [])) && !result.include?(parent) && parent != target
        result << parent
        current = parent
      end
      result
    end

    # Concerns included by target or its ancestors.
    def concerns(target)
      [target, *ancestors(target)].flat_map do |klass|
        klass.includes.filter_map { |name, scope| resolve(name, scope) }
      end.uniq
    end

    # The ViewComponent class of a component template: x_component.rb next to
    # x_component.html.erb or x_component/x_component.html.erb.
    def component(view)
      @components ||= {}
      return @components[view] if @components.key?(view)

      @components[view] =
        if view.view_path.nil?
          path = view.path.to_s
          base = File.basename(path).split('.').first
          dir = File.dirname(path)
          candidates = [File.join(dir, "#{base}.rb")]
          candidates << File.join(File.dirname(dir), "#{base}.rb") if File.basename(dir) == base
          candidates.lazy.filter_map { |candidate| by_path[candidate] }.first
        end
    end

    # The paths view can be rendered as: app/views/mailers/x/y is also x/y
    # when app/views/mailers is a view path.
    def logical_paths(view)
      @logical_paths ||= {}
      @logical_paths[view] ||=
        if (path = view.view_path)
          [path, *extra_view_roots.filter_map { |root| path.delete_prefix("#{root}/") if path.start_with?("#{root}/") }]
        else
          []
        end
    end

    # A method visible in klass: its own or one of its parents' and concerns'.
    # Returns [definition, defining target].
    def find_method(klass, name)
      [klass, *ancestors(klass), *concerns(klass)].each do |each_class|
        definition = each_class.find_method(name)
        return [definition, each_class] if definition
      end
      nil
    end

    # The view directory of a controller or mailer: admin/users for
    # app/controllers/admin/users_controller.rb.
    def view_dir(target)
      if (match = target.path.to_s.match(%r{(?:\A|/)(?:controllers|mailers)/(.+)\.rb\z})) && !match[1].start_with?('concerns/')
        match[1].delete_suffix('_controller')
      else
        underscore(target.definition_name.to_s).delete_suffix('_controller')
      end
    end

    private

    def direct_contexts(view)
      if (klass = component(view))
        return [Context.new(klass, nil)]
      end

      paths = logical_paths(view)
      return [] if paths.empty?

      result = []
      renderer_classes.each do |klass|
        prefixes = view_prefixes(klass)
        actions = inherited_actions(klass)
        actions.each do |action|
          result << Context.new(klass, action) if paths.include?(lookup(action.name.to_s, prefixes))
        end
        result << Context.new(klass, IMPLICIT) if paths.any? { |path| implicitly_rendered?(klass, path, actions) }
      end
      renders.each do |render|
        next if render.target.is_a?(Targets::View) || !renders_view?(render, view)

        result << Context.new(render.target, rendering_action(render))
      end
      if result.empty? && (path = paths.find { |each| each.start_with?('devise/') })
        parent = devise_parent(path.start_with?('devise/mailer/') ? :parent_mailer= : :parent_controller=)
        result << Context.new(parent, IMPLICIT) if parent
      end
      paths.each do |path|
        next unless path.start_with?('layouts/')

        layout = path.delete_prefix('layouts/')
        renderer_classes.each { |klass| result << Context.new(klass, nil) if layouts_for(klass).include?(layout) }
      end
      result.uniq
    end

    # The app class Devise's controllers or mailer inherit from.
    def devise_parent(setting)
      call = @app.initializers.flat_map { |initializer| initializer.find_calls(setting) }.last
      name = call&.arguments&.arguments&.first
      name = name.is_a?(Prism::StringNode) ? name.unescaped : nil
      name ||= 'ApplicationController' if setting == :parent_controller=
      name && class_named(name)
    end

    def renders_view?(render, view)
      paths = logical_paths(view)
      render.path.is_a?(Regexp) ? paths.any? { |path| render.path.match?(path) } : paths.include?(render.path)
    end

    # Templates rendered by klass without an action method of the app:
    # * show in its own directory when it has no show method (implicit action)
    # * templates and partials in the directories of a gem parent controller
    #   (devise/sessions/new), or rendered by its views (Administrate's
    #   `_collection`, `_flashes`, field partials)
    def implicitly_rendered?(klass, path, actions)
      dir = File.dirname(path)
      name = File.basename(path)
      return false if dir.start_with?('layouts')

      gem_parent = external_parent(klass)
      if gem_parent
        return true if gem_parent.start_with?('Administrate::') && path.match?(%r{\Afields/[^/]+/_[^/]+\z})
        return true if (view_prefixes(klass) - ['application']).include?(dir)
      end
      return false if name.start_with?('_') || mailer?(klass)

      dir == view_dir(klass) && actions.none? { |action| action.name.to_s == name }
    end

    # The gem class at the top of klass's ancestors, such as
    # Devise::SessionsController: its views are looked up in devise/sessions.
    def external_parent(klass)
      top = ancestors(klass).last || klass
      name = top.superclass_name.to_s.delete_prefix('::')
      name unless name.empty? || FRAMEWORK_CLASSES.include?(name) || by_name.key?(name)
    end

    # The action a render call in a class belongs to, nil when it is in a helper
    # method that any action may call.
    def rendering_action(render)
      definition = render.target.def_at(render.call.location.start_offset)
      definition if actions(render.target).any? { |action| action.equal?(definition) }
    end

    # Layouts a controller or mailer may render.
    def layouts_for(klass)
      @layouts ||= {}
      @layouts[klass] ||= begin
        call = [klass, *ancestors(klass)].lazy.filter_map { |each_class| each_class.layout_calls.last }.first
        if call
          argument = call.arguments&.arguments&.first
          names = layout_names(argument, klass)
          # layout "admin", only: :index: other actions use the default layout
          conditional = call.arguments.arguments.any? { |each| option(each, :only) || option(each, :except) }
          names += [default_layout(klass)] if conditional || argument.nil? || argument.is_a?(Prism::NilNode)
          names.uniq
        else
          [default_layout(klass)]
        end
      end
    end

    # layout "admin", layout :method_returning_a_name, layout -> { "admin" }
    def layout_names(argument, klass)
      case argument
      when Prism::StringNode
        [argument.unescaped]
      when Prism::SymbolNode
        definition, = find_method(klass, argument.unescaped.to_sym)
        definition ? string_literals(definition.body) : []
      when Prism::LambdaNode
        string_literals(argument.body)
      when Prism::CallNode
        # proc { ... } / lambda { ... }
        argument.block.is_a?(Prism::BlockNode) ? string_literals(argument.block.body) : []
      else
        []
      end
    end

    def string_literals(node, found = [])
      return found unless node

      found << node.unescaped if node.is_a?(Prism::StringNode)
      node.compact_child_nodes.each { |child| string_literals(child, found) }
      found.uniq
    end

    def default_layout(klass)
      [klass, *ancestors(klass)].each do |each_class|
        dir = view_dir(each_class)
        return dir if view_paths.include?("layouts/#{dir}")
      end
      mailer?(klass) ? 'mailer' : 'application'
    end

    # Directories templates of klass are looked up in, in order: its own, its
    # parents' and application/ (which Rails adds for ApplicationController).
    def view_prefixes(klass)
      @view_prefixes ||= {}
      @view_prefixes[klass] ||= begin
        prefixes = [klass, *ancestors(klass)].map { |each_class| view_dir(each_class) }
        gem_parent = external_parent(klass)
        prefixes << underscore(gem_parent).delete_suffix('_controller') if gem_parent
        prefixes.push('application').uniq
      end
    end

    # The first existing template among the prefixes; the first candidate when
    # none exists.
    def lookup(name, prefixes)
      candidates = prefixes.map { |prefix| "#{prefix}/#{name}" }
      candidates.find { |candidate| view_paths.include?(candidate) } || candidates.first
    end

    # Actions of klass and the ones it inherits from parent controllers.
    def inherited_actions(klass)
      own = actions(klass)
      inherited = ancestors(klass).flat_map { |parent| actions(parent) }
      own + inherited.reject { |action| own.any? { |each| each.name == action.name } }.uniq(&:name)
    end

    def actions(klass)
      @actions ||= {}
      @actions[klass] ||= klass.public_methods.reject { |definition| definition.receiver }
    end

    def renderer_classes
      @renderer_classes ||= (@app.controllers.reject { |controller| controller.respond_to?(:concern?) && controller.concern? } +
                             class_targets.select { |target| mailer?(target) }).uniq
    end

    def class_targets
      @class_targets ||= [*@app.controllers, *@app.models, *@app.app_files, *@app.lib_files].select(&:definition_name)
    end

    def by_name
      @by_name ||= class_targets.group_by(&:definition_name)
    end

    def by_path
      @by_path ||= class_targets.to_h { |target| [target.path.to_s, target] }
    end

    # Controllers by view directory, to look partials up in their parents'.
    def controllers_by_dir
      @controllers_by_dir ||= renderer_classes.group_by { |klass| view_dir(klass) }
    end

    # Resolves a constant reference the way Ruby does: from the innermost
    # lexical scope outwards.
    def resolve(name, scope)
      return unless name

      parts = scope.flat_map { |each| each.split('::') }
      parts.size.downto(0) do |i|
        candidate = [*parts.first(i), name].join('::')
        return by_name[candidate].first if by_name.key?(candidate)
      end
      nil
    end

    def view_paths
      @view_paths ||= @app.views.flat_map { |view| logical_paths(view) }.to_set
    end

    # Directories under app/views added with append_view_path/prepend_view_path.
    def extra_view_roots
      @extra_view_roots ||= renderer_classes.flat_map do |klass|
        (klass.find_calls(:append_view_path) + klass.find_calls(:prepend_view_path)).filter_map do |call|
          literals = string_literals(call.arguments)
          path = literals.size > 1 ? literals.join('/') : literals.first
          path&.match(%r{(?:\A|/)app/views/(.+?)/?\z})&.[](1)
        end
      end.uniq
    end

    def renders
      @renders ||= [*@app.views, *renderer_classes].flat_map do |target|
        renders = %i[render render_to_string].flat_map { |name| target.find_calls(name) }.select { |call| call.receiver.nil? }
                                               .filter_map { |call| parse_render(call, target) }
        renders + turbo_stream_renders(target) + activity_renders(target) + pagination_renders(target) +
          layout_option_renders(target) + mail_template_renders(target)
      end
    end

    # turbo_stream.replace("row", partial: "posts/post", locals: { post: @post })
    def turbo_stream_renders(target)
      TURBO_STREAM_ACTIONS.flat_map { |name| target.find_calls(name) }.filter_map do |call|
        receiver = call.receiver
        next unless receiver.is_a?(Prism::CallNode) && receiver.name == :turbo_stream

        options = call.arguments&.arguments&.find { |argument| hash?(argument) }
        next unless options && option(options, :partial)

        parse_render_options(options, call, target)
      end
    end

    # public_activity's render_activity(activity) renders
    # public_activity/<trackable>/_<action>.
    def activity_renders(target)
      return [] unless target.is_a?(Targets::View)

      %i[render_activity render_activities].flat_map { |name| target.find_calls(name) }.map do |call|
        local = Local.new(:activity, call.arguments&.arguments&.first, target)
        Render.new(:partial, %r{\Apublic_activity/(?:.+/)?_[^/]+\z}, call, target, [local])
      end
    end

    # render :show, layout: "bare" in a controller renders layouts/bare.
    def layout_option_renders(target)
      return [] if target.is_a?(Targets::View)

      %i[render mail].flat_map { |name| target.find_calls(name) }.filter_map do |call|
        next if call.receiver

        options = call.arguments&.arguments&.find { |argument| hash?(argument) }
        layout = literal(option(options, :layout))
        Render.new(:template, "layouts/#{layout}", call, target, []) if layout
      end
    end

    # mail(template_path: "comment_mailer/#{type}", template_name: "notice")
    # in a mailer method; the options may be in a local hash.
    def mail_template_renders(target)
      return [] if target.is_a?(Targets::View) || !mailer?(target)

      target.find_calls(:mail).filter_map do |call|
        next if call.receiver

        options = mail_options(call, target)
        path = name_pattern(option(options, :template_path))
        name = name_pattern(option(options, :template_name))
        next unless path || name

        definition = target.def_at(call.location.start_offset)
        name ||= definition&.name&.to_s
        next unless name

        path ||= view_dir(target)
        Render.new(:template, join_pattern(path, name), call, target, [])
      end
    end

    def mail_options(call, target)
      argument = call.arguments&.arguments&.first
      # mail(settings) / mail(settings.merge(headers))
      argument = argument.receiver while argument.is_a?(Prism::CallNode) && argument.name == :merge && argument.receiver
      return argument if hash?(argument)
      return unless argument.is_a?(Prism::LocalVariableReadNode)

      write = target.lvar_writes.select do |each|
        each.name == argument.name && each.end_offset <= call.location.start_offset &&
          target.def_at(each.start_offset).equal?(target.def_at(call.location.start_offset))
      end.max_by(&:start_offset)
      value = write&.value
      value = value.receiver while value.is_a?(Prism::CallNode) && value.name == :merge && value.receiver
      value if hash?(value)
    end

    # "a/#{x}" + "/" + "b" as a string, or an anchored Regexp when either is one.
    def join_pattern(path, name)
      return "#{path}/#{name}" unless path.is_a?(Regexp) || name.is_a?(Regexp)

      parts = [path, name].map { |part| part.is_a?(Regexp) ? part.source : Regexp.escape(part) }
      Regexp.new("\\A#{parts.join('/')}\\z")
    end

    # Kaminari's paginate(records, theme: "x") renders kaminari/(x/)_*.
    def pagination_renders(target)
      return [] unless target.is_a?(Targets::View)

      target.find_calls(:paginate).select { |call| call.receiver.nil? }.map do |call|
        options = call.arguments&.arguments&.find { |argument| hash?(argument) }
        theme = literal(option(options, :theme))
        dir = theme ? "kaminari/#{Regexp.escape(theme)}" : 'kaminari'
        Render.new(:partial, %r{\A#{dir}/_[^/]+\z}, call, target, [])
      end
    end

    def hash?(node)
      node.is_a?(Prism::KeywordHashNode) || node.is_a?(Prism::HashNode)
    end

    def parse_render(call, target)
      arguments = call.arguments&.arguments || []
      first = arguments.first
      options = arguments.find { |argument| hash?(argument) }
      from_view = target.is_a?(Targets::View)
      return if from_view && target.view_path.nil?

      prefixes = render_prefixes(target)

      case first
      when Prism::StringNode, Prism::SymbolNode, Prism::InterpolatedStringNode, Prism::InterpolatedSymbolNode
        name = name_pattern(first)
        if from_view
          # render "row", item: x  or  render "row", locals: { item: x }
          locals = hash_locals(option(options, :locals) || options, target)
          Render.new(:partial, partial_path(name, prefixes), call, target, locals)
        else
          Render.new(:template, template_path(name, prefixes), call, target, [])
        end
      when Prism::KeywordHashNode, Prism::HashNode
        parse_render_options(first, call, target)
      when nil
        nil
      else
        # render @posts / render post: posts/_post with the local post
        name = expression_name(first)
        return unless name

        singular = name.end_with?('ies') ? "#{name.delete_suffix('ies')}y" : name.delete_suffix('s')
        plural = name == singular ? "#{name}s" : name
        local = Local.new(singular.to_sym, first, target)
        Render.new(:partial, record_partial(singular, plural), call, target, [local])
      end
    end

    def parse_render_options(options, call, target)
      prefixes = render_prefixes(target)
      if (partial = name_pattern(option(options, :partial)))
        name = partial.is_a?(Regexp) ? 'object' : partial
        Render.new(:partial, partial_path(partial, prefixes), call, target, option_locals(options, name, target))
      elsif (template = name_pattern(option(options, :template)) || file_template(option(options, :file)))
        Render.new(:template, template_path(template, []), call, target, hash_locals(option(options, :locals), target))
      elsif (action = name_pattern(option(options, :action)))
        Render.new(:template, template_path(action, prefixes), call, target, [])
      end
    end

    # render file: Rails.root.join("app/views/layouts/mailer/base")
    def file_template(node)
      literals = string_literals(node)
      path = literals.size > 1 ? literals.join('/') : literals.first
      path&.match(%r{(?:\A|/)app/views/(.+?)(?:\.[\w+]+)*\z})&.[](1)
    end

    def render_prefixes(target)
      if target.is_a?(Targets::View)
        partial_prefixes(File.dirname(target.view_path.to_s))
      else
        view_prefixes(target)
      end
    end

    # The partial of a record: posts/_post, or what the model's to_partial_path
    # returns ("cards/#{super}" is cards/comments/_comment).
    def record_partial(singular, plural)
      default = "#{plural}/#{singular}"
      model = class_named(camelize(singular))
      definition = model&.find_method(:to_partial_path)
      value = definition && last_value(definition.body)
      name =
        case value
        when Prism::StringNode
          value.unescaped
        when Prism::InterpolatedStringNode
          if value.parts.all? { |part| part.is_a?(Prism::StringNode) || super_call?(part) }
            value.parts.map { |part| part.is_a?(Prism::StringNode) ? part.unescaped : default }.join
          end
        end
      partial_path(name || default, [])
    end

    def super_call?(part)
      part.is_a?(Prism::EmbeddedStatementsNode) &&
        [Prism::ForwardingSuperNode, Prism::SuperNode].any? { |type| part.statements&.body&.last.is_a?(type) }
    end

    def last_value(body)
      body.is_a?(Prism::StatementsNode) ? body.body.last : body
    end

    # A literal name, or a Regexp for an interpolated one ("events/#{x}").
    def name_pattern(node)
      case node
      when Prism::StringNode, Prism::SymbolNode
        node.unescaped
      when Prism::InterpolatedStringNode, Prism::InterpolatedSymbolNode
        node.parts.map do |part|
          part.is_a?(Prism::StringNode) ? Regexp.escape(part.unescaped) : DYNAMIC
        end.join.then { |source| Regexp.new(source.gsub(%r{\A/}, '')) }
      end
    end

    # Stands for an interpolated part of a name.
    DYNAMIC = '(?:.+)'

    def option_locals(options, partial, target)
      locals = hash_locals(option(options, :locals), target)
      value = option(options, :collection) || option(options, :object)
      if value
        name = literal(option(options, :as)) || File.basename(partial)
        locals << Local.new(name.to_sym, value, target)
      end
      locals
    end

    def hash_locals(hash, target)
      return [] unless hash.is_a?(Prism::KeywordHashNode) || hash.is_a?(Prism::HashNode)

      hash.elements.filter_map do |element|
        next unless element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode)

        Local.new(element.key.unescaped.to_sym, element.value, target)
      end
    end

    def option(hash, key)
      return unless hash.is_a?(Prism::KeywordHashNode) || hash.is_a?(Prism::HashNode)

      hash.elements.find do |element|
        element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == key.to_s
      end&.value
    end

    def literal(node)
      node.unescaped if node.is_a?(Prism::StringNode) || node.is_a?(Prism::SymbolNode)
    end

    def expression_name(node)
      case node
      when Prism::InstanceVariableReadNode then node.name.to_s.delete_prefix('@')
      when Prism::LocalVariableReadNode, Prism::CallNode then node.name.to_s
      end
    end

    def partial_path(name, prefixes)
      return partial_pattern(name, prefixes) if name.is_a?(Regexp)

      name = name.delete_prefix('/')
      if name.include?('/')
        "#{File.dirname(name)}/_#{File.basename(name)}"
      else
        lookup("_#{name}", prefixes)
      end
    end

    def template_path(name, prefixes)
      if name.is_a?(Regexp)
        source = name.source
        source = "(?:#{prefixes.map { |prefix| Regexp.escape(prefix) }.join('|')})/#{source}" unless source.include?('/') || prefixes.empty?
        return Regexp.new("\\A#{source}\\z")
      end

      name = name.delete_prefix('/')
      name.include?('/') ? name : lookup(name, prefixes)
    end

    # The file name of a partial starts with an underscore:
    # "events/#{x}" matches events/_<anything>, "#{x}/body" <anything>/_body.
    def partial_pattern(name, prefixes)
      source = name.source
      slash = source.rindex('/')
      source =
        if slash
          "#{source[0..slash]}_#{source[slash + 1..]}"
        else
          "(?:#{prefixes.map { |prefix| Regexp.escape(prefix) }.join('|')})/_#{source}"
        end
      Regexp.new("\\A#{source}\\z")
    end

    # A partial rendered from a view in dir is looked up in the directories of
    # the controllers rendering that dir and their parents, then application/.
    def partial_prefixes(dir)
      controllers = controllers_by_dir[dir] || []
      [dir, *controllers.flat_map { |klass| view_prefixes(klass) }, 'application'].uniq
    end

    def camelize(name)
      name.split('_').map(&:capitalize).join
    end

    def underscore(name)
      name.gsub('::', '/').gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
    end
  end
end
