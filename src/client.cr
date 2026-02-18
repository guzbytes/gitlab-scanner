require "http"
require "uri"
require "./models"

module GitLab
  class Client
    getter base_url : String
    getter token : String?
    getter department_prefix : String?

    def initialize(
      @base_url : String = "https://gitlab.com",
      @token : String? = nil,
      @department_prefix : String? = nil
    )
      @base_url = @base_url.rstrip('/')
    end

    ###########################################################################
    # STREAMING PAGINATION HELPERS
    ###########################################################################

    # Streams ALL pages: fetches a page, yields projects, moves to next page.
    # Does NOT accumulate results in memory.
    private def paginate_yield(endpoint : String, headers : HTTP::Headers? = nil) : Nil
      page = 1

      loop do
        page_url = add_or_replace_query(endpoint, "page", page.to_s)
        response = HTTP::Client.get(page_url, headers: headers)

        # Handle non-success (stop streaming)
        break unless response.status.success?

        begin
          batch = Array(GitLabProject).from_json(response.body)
        rescue e
          STDERR.puts "JSON parse error on page #{page}: #{e.message}"
          break
        end

        batch.each { |proj| yield proj }

        # Next page header
        next_page = response.headers["X-Next-Page"]?
        break if next_page.nil? || next_page.empty?
        page = next_page.to_i
      end
    end

    # Streams ONLY the first page.
    private def first_page_yield(endpoint : String, headers : HTTP::Headers? = nil) : Nil
      page_url = add_or_replace_query(endpoint, "page", "1")
      response = HTTP::Client.get(page_url, headers: headers)
      return unless response.status.success?

      begin
        batch = Array(GitLabProject).from_json(response.body)
      rescue e
        STDERR.puts "JSON parse error on first page: #{e.message}"
        return
      end

      batch.each { |proj| yield proj }
    end

    # Adds/replaces a query parameter in a URL (Windows/Unix safe).
    private def add_or_replace_query(url : String, key : String, value : String) : String
      uri = URI.parse(url)
      params = uri.query ? URI::Params.parse(uri.query.not_nil!) : URI::Params.new
      begin
        params.delete(key)
      rescue
        # ignore deletion errors
      end
      params[key] = value
      uri.query = params.to_s
      uri.to_s
    end

    ###########################################################################
    # PROJECT LISTING (ALL FOUR METHODS → STREAMING)
    ###########################################################################

    # Auto-selects: with token → internal; without token → public (streaming).
    def list_projects(per_page : Int32 = 100, &block : GitLabProject ->) : Nil
      if token
        list_internal_projects(per_page) { |p| yield p }
      else
        list_public_projects(per_page) { |p| yield p }
      end
    end

    # PUBLIC (all pages) — streaming
    def list_public_projects(per_page : Int32 = 100, &block : GitLabProject ->) : Nil
      endpoint = "#{base_url}/api/v4/projects?visibility=public&per_page=#{per_page}&order_by=created_at&sort=desc"
      paginate_yield(endpoint, headers: nil) { |p| yield p }
    end

    # INTERNAL visible with token (all pages) — streaming
    def list_internal_projects(per_page : Int32 = 100, &block : GitLabProject ->) : Nil
      headers = token ? HTTP::Headers{ "PRIVATE-TOKEN" => token.not_nil! } : nil
      endpoint = "#{base_url}/api/v4/projects?visibility=internal&per_page=#{per_page}&order_by=last_activity_at&sort=desc"
      paginate_yield(endpoint, headers: headers) { |p| yield p }
    end

    # PUBLIC (first page only) — streaming
    def list_first_page_public(per_page : Int32 = 100, &block : GitLabProject ->) : Nil
      endpoint = "#{base_url}/api/v4/projects?visibility=public&per_page=#{per_page}"
      first_page_yield(endpoint, headers: nil) { |p| yield p }
    end

    # INTERNAL (first page only) — streaming
    def list_first_page_internal(per_page : Int32 = 100, &block : GitLabProject ->) : Nil
      headers = token ? HTTP::Headers{ "PRIVATE-TOKEN" => token.not_nil! } : nil
      endpoint = "#{base_url}/api/v4/projects?visibility=internal&per_page=#{per_page}"
      first_page_yield(endpoint, headers: headers) { |p| yield p }
    end

    ###########################################################################
    # USER / GROUP HELPERS
    ###########################################################################

    # Get user by REAL user id (nil-safe + parse-safe)
    def get_user(id : Int64) : GitLabUser?
      headers = token ? HTTP::Headers{ "PRIVATE-TOKEN" => token.not_nil! } : nil
      url = "#{base_url}/api/v4/users/#{id}"
      response = HTTP::Client.get(url, headers: headers)
      return nil unless response.status.success?

      begin
        GitLabUser.from_json(response.body)
      rescue
        nil
      end
    end

    # Resolve REAL user id from a user namespace (ns.path = username)
    def resolve_user_id_from_namespace(ns : GitLabNamespace) : Int64?
      headers = token ? HTTP::Headers{ "PRIVATE-TOKEN" => token.not_nil! } : nil
      url = "#{base_url}/api/v4/users?username=#{ns.path}"
      response = HTTP::Client.get(url, headers: headers)

      begin
        arr = Array(GitLabUser).from_json(response.body)
        return nil if arr.empty?
        arr.first.id
      rescue
        nil
      end
    end

    def get_group(id : Int64) : GitLabGroup
      headers = token ? HTTP::Headers{ "PRIVATE-TOKEN" => token.not_nil! } : nil
      url = "#{base_url}/api/v4/groups/#{id}"
      response = HTTP::Client.get(url, headers: headers)
      GitLabGroup.from_json(response.body)
    end

    def get_group_members(group_id : Int64) : Array(GitLabGroupMember)
      headers = token ? HTTP::Headers{ "PRIVATE-TOKEN" => token.not_nil! } : nil
      url = "#{base_url}/api/v4/groups/#{group_id}/members?per_page=100"
      response = HTTP::Client.get(url, headers: headers)
      return [] of GitLabGroupMember unless response.status.success?
      Array(GitLabGroupMember).from_json(response.body)
    end

    ###########################################################################
    # DEPARTMENT FILTER
    ###########################################################################

    # Decide if a user belongs to the department (prefix match)
    def user_from_department?(user : GitLabUser) : Bool
      return true if department_prefix.nil?
      prefix = department_prefix.not_nil!
      (user.organization || "").starts_with?(prefix) ||
      (user.work_information || "").starts_with?(prefix)
    end

    # Decide if ANY member of a group belongs to the department
    def group_from_department?(group_id : Int64) : Bool
      return true if department_prefix.nil?
      prefix = department_prefix.not_nil!
      members = get_group_members(group_id)

      members.any? do |m|
        user = get_user(m.id)
        next false if user.nil?
        (user.organization || "").starts_with?(prefix) ||
        (user.work_information || "").starts_with?(prefix)
      end
    end

    # Main decision: does this project belong to the department?
    def project_from_department?(project : GitLabProject) : Bool
      ns = project.namespace

      case ns.kind
      when "user"
        real_id = resolve_user_id_from_namespace(ns)
        return false if real_id.nil?
        user = get_user(real_id)
        return false if user.nil?
        return user_from_department?(user)


      when "group"
        return group_from_department?(ns.id)

      else
        # If no prefix was provided → everything counts as positive
        return department_prefix.nil?
      end
    end
  end
end