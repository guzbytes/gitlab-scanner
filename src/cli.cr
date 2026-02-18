require "./client"
require "./repo_scanner"

module CLI
  # Options holder
  struct Options
    property base_url : String = "https://gitlab.com"
    property mode : String = "finder"          # finder | scanner
    property per_page : Int32 = 100
    property token : String? = nil
    property out_file : String? = nil
    property department_prefix : String? = nil
    property visibility : String = "public"   # public | internal
    property first_page_only : Bool = false
    property in_file : String? = nil
    property rules_file : String? = nil

  end

  # Parse command-line arguments
  def self.parse_argv(argv = ARGV) : Options
    opts = Options.new
    i = 0

    while i < argv.size
      case argv[i]
      when "--base-url"          then i += 1; opts.base_url = argv[i]? || opts.base_url
      when "--mode"              then i += 1; opts.mode = (argv[i]? || "finder").downcase
      when "--per-page"          then i += 1; opts.per_page = (argv[i]? || "100").to_i
      when "--token"             then i += 1; opts.token = argv[i]?
      when "--department-prefix" then i += 1; opts.department_prefix = argv[i]?
      when "--first-page-only"   then opts.first_page_only = true
      when "--visibility"       then i += 1; opts.visibility = (argv[i]? || "public").downcase
      when "--out-file"          then i += 1; opts.out_file = argv[i]?
      when "--in-file"           then i += 1; opts.in_file = argv[i]?
      when "--rules"             then i += 1; opts.rules_file = argv[i]?
      when "-h", "--help"        then print_help; exit 0
      end
      i += 1
    end

    opts
  end

  # Help message (indent every line inside the heredoc)
  def self.print_help
    puts <<-TXT
      GitLab Finder and secret scanner

      
      Modes:
        --mode finder       List repositories (default)
        --mode scanner      Scan repositories for secrets


      Finder options:
        --base-url <url>          GitLab base URL (default: https://gitlab.com)
        
      --visibility public         List public projects (default)
      --visibility internal       List internal projects (requires token)

        --token <TOKEN>           GitLab token (overrides GITLAB_TOKEN)
        --out-file <path>         Save matched repository URLs (one per line)
        --department-prefix <x>   Department prefix (e.g., "SI")
                                  If omitted → ALL repos are considered positive
        --first-page-only         Only fetch the first page (for quick tests)
        -h, --help                Show this help
          
      Scanner mode options:
        --in-file <path>          Required. File with repo URLs
        --rules <path>            Required. YAML rule file
        --out-file <path>         Optional. Output text
      Environment:
        GITLAB_TOKEN              Default token if --token is not used
    TXT
  end

  # Main execution (streaming end-to-end)
  def self.run
    opts  = parse_argv
    token = opts.token || ENV["GITLAB_TOKEN"]? 
    case opts.mode
      when "finder"
        run_finder(opts, token)
      when "scanner"
        run_scanner(opts, token)
      else
        abort "Unknown mode: #{opts.mode} (use finder | scanner)"
      end
  end

  
  # ============================================================
  #                      FINDER MODE
  # ============================================================
  def self.run_finder(opts : Options, token : String?)
    client = GitLab::Client.new(opts.base_url, token, opts.department_prefix)

    out = opts.out_file ? File.open(opts.out_file.not_nil!, "w") : nil
    matched = 0

    puts "[DEPARTMENT]: #{client.department_prefix || "ALL"}"


     # Reusable processor for each streamed project
    process = ->(p : GitLabProject) do
      if client.project_from_department?(p)
        url = p.web_url || "#{opts.base_url}/#{p.path_with_namespace}"
        puts url
        out.try &.puts(url)
        out.try &.flush
        matched += 1
      end
    end

    
    case opts.visibility
      when "public"
          if opts.first_page_only
            client.list_first_page_public(opts.per_page) { |p| process.call(p) }
          else
            client.list_public_projects(opts.per_page)   { |p| process.call(p) }
          end

      when "internal"
          puts "ERROR: Internal visibility requires authentication token" if token.nil?
          if opts.first_page_only
            client.list_first_page_internal(opts.per_page) { |p| process.call(p) }
          else
            client.list_internal_projects(opts.per_page)   { |p| process.call(p) }
          end
        

      else
        abort "ERROR: visibility must be 'public' or 'internal'"
      end
    STDERR.puts "Repos matched: #{matched}"
      
  end
  
  
  # ============================================================
  #                      SCANNER MODE
  # ============================================================
  def self.run_scanner(opts : Options, token : String?)
    unless opts.in_file && opts.rules_file
      abort "scanner mode requires: --in-file <file> and --rules <file>"
    end

    # Load repos
    repos = File.read_lines(opts.in_file.not_nil!)
                 .map(&.strip)
                 .reject { |l| l.empty? || l.starts_with?("#") }

    abort "No repos in input file" if repos.empty?

    # Load rules
    rules, names = RepoScanner.load_rules(opts.rules_file.not_nil!)

    # Output target
    out_io = opts.out_file ? File.open(opts.out_file.not_nil!, "w") : STDOUT

    repos.each do |repo_url|
      findings = RepoScanner.scan_repo(repo_url, opts.base_url, token, rules, names)
      next if findings.empty?

      out_io.puts repo_url
      out_io.puts "----------------------------------------"
      findings.each { |f| out_io.puts f }
      out_io.puts
    end

    out_io.close unless out_io == STDOUT
  end

end