# repo_scanner.cr
require "json"
require "yaml"
require "http/client"
require "uri"

module RepoScanner
  # ============================
  #       RULES STRUCTS
  # ============================
  struct Rule
    include YAML::Serializable
    property name : String
    property regex : String
    property flags : String? = nil
  end

  struct RulesConfig
    include YAML::Serializable
    property rules : Array(Rule)
  end

  # ============================
  #      REGEX BUILD UTIL
  # ============================
  def self.build_regex(pattern : String, flags : String?) : Regex
    opts = Regex::Options::None
    if flags
      flags.downcase.each_char do |c|
        case c
        when 'i' then opts |= Regex::Options::IGNORE_CASE
        when 'm' then opts |= Regex::Options::MULTILINE
        when 'x' then opts |= Regex::Options::EXTENDED
        end
      end
    end
    Regex.new(pattern, opts)
  end

  def self.load_rules(path : String) : {Array(Regex), Array(String)}
    yaml = File.read(path)
    cfg  = RulesConfig.from_yaml(yaml)
    raise "No hay reglas en #{path}" if cfg.rules.empty?
    rules = cfg.rules.map { |r| build_regex(r.regex, r.flags) }
    names = cfg.rules.map(&.name)
    {rules, names}
  end

  # ============================
  #      PATH ENCODING FIX
  # ============================
  def self.encode_project_id(path : String)
    path.lstrip("/").sub(/\.git$/, "").gsub("/", "%2F")
  end

  def self.percent_encode_path_keep_slash(path : String) : String
    String.build do |io|
      path.each_byte do |b|
        if (b >= 'A'.ord && b <= 'Z'.ord) ||
           (b >= 'a'.ord && b <= 'z'.ord) ||
           (b >= '0'.ord && b <= '9'.ord) ||
           b == '-'.ord || b == '_'.ord || b == '.'.ord || b == '~'.ord || b == '/'.ord
          io << b.chr
        else
          io << '%' << b.to_s(16).upcase.rjust(2, '0')
        end
      end
    end
  end

  # ============================
  #       GITLAB API CLIENT
  # ============================
  class Client
    @api_base : String
    @token : String?

    def initialize(base_url : String, token : String?)
      base = base_url.rstrip('/')
      @api_base = "#{base}/api/v4"
      @token = token
    end

    private def headers(accept = "application/json") : HTTP::Headers
      h = HTTP::Headers{
        "User-Agent" => "Crystal-Repo-Scanner/1.0",
        "Accept"     => accept,
      }
      if @token
        h["PRIVATE-TOKEN"] = @token.not_nil!
        h["Authorization"] = "Bearer #{@token.not_nil!}"
      end
      h
    end

    private def get(url : String, raw = false) : HTTP::Client::Response
      h = raw ? headers("application/octet-stream") : headers
      resp = HTTP::Client.get(url, headers: h)
      unless resp.status_code >= 200 && resp.status_code < 300
        raise "GitLab API error #{resp.status_code} for #{url}"
      end
      resp
    end

    def project_info(project_id_enc : String) : JSON::Any
      url = "#{@api_base}/projects/#{project_id_enc}"
      JSON.parse(get(url).body)
    end

    def list_tree(project_id_enc : String, ref : String, per_page : Int32 = 100) : Array(JSON::Any)
      page = 1
      results = [] of JSON::Any
      loop do
        url = "#{@api_base}/projects/#{project_id_enc}/repository/tree?recursive=true&per_page=#{per_page}&page=#{page}&ref=#{URI.encode_path(ref)}"
        resp = get(url)
        arr = JSON.parse(resp.body).as_a
        results.concat(arr)
        nxt = resp.headers["X-Next-Page"]?
        break if nxt.nil? || nxt.empty?
        page = nxt.to_i
      end
      results
    end

    def raw_file(project_id_enc : String, ref : String, path : String) : String
      enc = RepoScanner.percent_encode_path_keep_slash(path)
      url = "#{@api_base}/projects/#{project_id_enc}/repository/files/#{enc}/raw?ref=#{URI.encode_path(ref)}"
      get(url, raw: true).body
    end
  end

  # ============================
  #       SCAN FUNCTION
  # ============================
  def self.scan_repo(repo_url : String, api_base_url : String, token : String?, rules : Array(Regex), names : Array(String)) : Array(String)
    uri = URI.parse(repo_url)
    repo_base = "#{uri.scheme}://#{uri.host}"
    client = Client.new(repo_base, token)

    project_path = uri.path.not_nil!
    pid  = encode_project_id(project_path)

    info  = client.project_info(pid).as_h
    branch = info["default_branch"]?.try(&.as_s) || "main"

    tree = client.list_tree(pid, branch)
    blobs = tree.select { |x| x.as_h["type"].as_s == "blob" }

    out = [] of String

    blobs.each do |item|
      file = item.as_h["path"].as_s

      content = ""
      begin
        content = client.raw_file(pid, branch, file)
      rescue
        next
      end

      # Ignora binarios de forma simple
      next if content.includes?("\u0000")

      rules.each_with_index do |rx, idx|
        begin
          content.scan(rx) do |m|
            matched = m[0]
            trimmed = matched.size > 200 ? matched[0, 200] + "..." : matched
            out << "#{file}: #{trimmed}  (#{names[idx]})"
          end
        rescue
          # ignora errores de regex por archivo
        end
      end
    end

    out
  end
end