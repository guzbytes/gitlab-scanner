require "json"

# Namespace inside a project (can be user or group)
struct GitLabNamespace
  include JSON::Serializable

  property id : Int64
  property name : String
  property path : String
  property kind : String
end

# Main project structure returned by GitLab
struct GitLabProject
  include JSON::Serializable

  property id : Int64
  property name : String

  @[JSON::Field(key: "path_with_namespace")]
  property path_with_namespace : String

  property visibility : String

  @[JSON::Field(key: "web_url")]
  property web_url : String?

  @[JSON::Field(key: "default_branch")]
  property default_branch : String?

  property namespace : GitLabNamespace
end

# User object returned by GitLab
struct GitLabUser
  include JSON::Serializable

  property id : Int64
  property username : String
  property name : String
  property organization : String?
  property work_information : String?
end

# Group object returned by GitLab
struct GitLabGroup
  include JSON::Serializable

  property id : Int64
  property name : String
  property path : String

  @[JSON::Field(key: "full_name")]
  property full_name : String?

  @[JSON::Field(key: "full_path")]
  property full_path : String
end

# Group member object
struct GitLabGroupMember
  include JSON::Serializable

  property id : Int64
  property name : String
  property username : String
  property organization : String?
  property work_information : String?
end