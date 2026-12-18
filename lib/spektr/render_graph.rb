module Spektr
  # Which code renders each view, so instance variables and partial locals can
  # be followed into templates:
  #
  # * controller actions render `<controller path>/<action>`, or what they pass
  #   to `render :edit`, `render "posts/show"`, `render template:`/`action:`
  # * mailer methods render `<mailer path>/<method>`
  # * layouts are rendered for the controllers using them: `layout "admin"`, a
  #   layout named after the controller, or `application`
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
      result = renders.select { |render| render.kind == :partial && render.path == view.view_path }
                      .map(&:target).grep(Targets::View).uniq
      result = (result + result.flat_map { |renderer| renderer_views(renderer, seen) }).uniq - [view]
      @renderer_views[view] = result
    end

    # Values passed to partial view as the local name.
    def locals(view, name)
      renders.select { |render| render.kind == :partial && render.path == view.view_path }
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
        next false unless definition

        context.definition.nil? || definition.equal?(context.definition) ||
          action_definitions.none? { |action| action.equal?(definition) }
      end.map { |write| [write, klass] }

      inherited = (ancestors(klass) + concerns(klass)).flat_map do |target|
        target.ivar_writes.select { |write| write.name == name && target.def_at(write.start_offset) }
              .map { |write| [write, target] }
      end
      own + inherited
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
      path = view.view_path
      return [] unless path

      result = []
      renderer_classes.each do |klass|
        dir = view_dir(klass)
        actions(klass).each do |action|
          result << Context.new(klass, action) if "#{dir}/#{action.name}" == path
        end
      end
      renders.each do |render|
        next if render.target.is_a?(Targets::View) || render.path != path

        result << Context.new(render.target, rendering_action(render))
      end
      if path.start_with?('layouts/')
        layout = path.delete_prefix('layouts/')
        renderer_classes.each { |klass| result << Context.new(klass, nil) if layout_for(klass) == layout }
      end
      result
    end

    # The action a render call in a class belongs to, nil when it is in a helper
    # method that any action may call.
    def rendering_action(render)
      definition = render.target.def_at(render.call.location.start_offset)
      definition if actions(render.target).any? { |action| action.equal?(definition) }
    end

    def layout_for(klass)
      [klass, *ancestors(klass)].each do |each_class|
        call = each_class.layout_calls.last
        next unless call

        argument = call.arguments&.arguments&.first
        return argument.unescaped if argument.is_a?(Prism::StringNode) || argument.is_a?(Prism::SymbolNode)

        # dynamic layout: could be any
        return nil
      end
      [klass, *ancestors(klass)].each do |each_class|
        dir = view_dir(each_class)
        return dir if view_paths.include?("layouts/#{dir}")
      end
      mailer?(klass) ? 'mailer' : 'application'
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
      @view_paths ||= @app.views.filter_map(&:view_path)
    end

    def renders
      @renders ||= [*@app.views, *renderer_classes].flat_map do |target|
        target.find_calls(:render).select { |call| call.receiver.nil? }.filter_map { |call| parse_render(call, target) }
      end
    end

    def parse_render(call, target)
      arguments = call.arguments&.arguments || []
      first = arguments.first
      options = arguments.find { |argument| argument.is_a?(Prism::KeywordHashNode) || argument.is_a?(Prism::HashNode) }
      from_view = target.is_a?(Targets::View)
      dir = from_view ? File.dirname(target.view_path.to_s) : view_dir(target)

      case first
      when Prism::StringNode, Prism::SymbolNode
        name = first.unescaped
        if from_view
          # render "row", item: x  or  render "row", locals: { item: x }
          locals = hash_locals(option(options, :locals) || options, target)
          Render.new(:partial, partial_path(name, dir), call, target, locals)
        else
          Render.new(:template, template_path(name, dir), call, target, [])
        end
      when Prism::KeywordHashNode, Prism::HashNode
        if (partial = literal(option(first, :partial)))
          Render.new(:partial, partial_path(partial, dir), call, target, option_locals(first, partial, target))
        elsif (template = literal(option(first, :template)))
          Render.new(:template, template.delete_prefix('/'), call, target, [])
        elsif (action = literal(option(first, :action)))
          Render.new(:template, template_path(action, dir), call, target, [])
        end
      when nil
        nil
      else
        # render @posts / render post: posts/_post with the local post
        name = expression_name(first)
        return unless name

        singular = name.end_with?('ies') ? "#{name.delete_suffix('ies')}y" : name.delete_suffix('s')
        plural = name == singular ? "#{name}s" : name
        local = Local.new(singular.to_sym, first, target)
        Render.new(:partial, "#{plural}/_#{singular}", call, target, [local])
      end
    end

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

    def partial_path(name, dir)
      name = name.delete_prefix('/')
      if name.include?('/')
        "#{File.dirname(name)}/_#{File.basename(name)}"
      else
        "#{dir}/_#{name}"
      end
    end

    def template_path(name, dir)
      name = name.delete_prefix('/')
      name.include?('/') ? name : "#{dir}/#{name}"
    end

    def underscore(name)
      name.gsub('::', '/').gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
    end
  end
end
