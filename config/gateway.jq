# Demo behaviour
# Generate exact inference routes and keep management paths away from the upstreams
def http_filter($name; $type; $settings):
  {name:$name, typed_config:({"@type":("type.googleapis.com/" + $type)} + $settings)};

def oauth_type: "envoy.extensions.filters.http.oauth2.v3.OAuth2";
def without_oauth:
  {typed_per_filter_config:{"envoy.filters.http.oauth2":{
    "@type":"type.googleapis.com/envoy.config.route.v3.FilterConfig", disabled:true
  }}};

def endpoint($host; $port):
  {endpoint:{address:{socket_address:{address:$host, port_value:$port}}}};

def cluster($name; $endpoints):
  {
    name:$name,
    type:"STRICT_DNS",
    dns_lookup_family:"V4_ONLY",
    connect_timeout:"1s",
    lb_policy:"ROUND_ROBIN",
    load_assignment:{cluster_name:$name, endpoints:[{lb_endpoints:$endpoints}]}
  };

def model_routes($modes; $models):
  [$modes[] as $mode |
    $models | keys[] as $model |
    (if $mode == "staff" then ["infer", "ready"] else ["infer"] end)[] as $action |
    ("/v2/models/" + $model + "/" + $action) as $path |
    {
      match:{
        path:("/" + $mode + "/inference" + $path),
        headers:[{name:":method", string_match:{exact:(if $action == "infer" then "POST" else "GET" end)}}]
      },
      route:{cluster:"inference", prefix_rewrite:$path, timeout:"2s"}
    } as $route |
    if $action == "ready" then
      # Demo behaviour
      # Show browser users that staff sign-in succeeded and the model is ready
      ($route |
        .match.headers += [{name:"accept", string_match:{contains:"text/html"}}] |
        .typed_per_filter_config = {"envoy.filters.http.lua":{
          "@type":"type.googleapis.com/envoy.extensions.filters.http.lua.v3.LuaPerRoute",
          name:"staff_ready"
        }}),
      $route
    elif $mode == "staff" then $route
    else $route + without_oauth end];

# Demo support
# Use the callback host before setting OAuth cookies, including when the browser starts on the loopback IP
def staff_host_redirects($oidc; $routes):
  ($oidc.redirect_uri | split("/")[2] | sub(":443$"; "")) as $authority |
  [$routes[] |
    .match.headers += [{name:":authority", string_match:{exact:$authority, ignore_case:true}, invert_match:true}] |
    del(.route, .direct_response) + without_oauth + {
      redirect:{https_redirect:true, host_redirect:$authority, response_code:"TEMPORARY_REDIRECT"}
    }
  ];

# Demo behaviour
# Verify API tokens against the configured issuer, audience and public keys
def jwt($oidc; $audience; $issuers):
  ($issuers | with_entries(.value |= {
    issuer, audiences:[.audience], require_expiration:true,
    from_headers:[{name:"Authorization", value_prefix:"Bearer "}],
    local_jwks:{inline_string:(.jwks | tojson)}
  })) as $local |
  http_filter("envoy.filters.http.jwt_authn"; "envoy.extensions.filters.http.jwt_authn.v3.JwtAuthentication"; {
    providers:($local + {
      _remote:{
        issuer:$oidc.issuer, audiences:[$audience], require_expiration:true,
        from_headers:[{name:"Authorization", value_prefix:"Bearer "}],
        remote_jwks:{
          http_uri:{uri:$oidc.jwks_uri, cluster:"_oidc", timeout:"2s"},
          cache_duration:"300s"
        }
      }
    }),
    rules:([
      {match:{prefix:"/remote/"}, requires:{provider_name:"_remote"}}
    ] + (if ($local | length) > 0 then [{
      match:{prefix:"/local/"},
      requires:([$local | keys[] | {provider_name:.}] |
        if length == 1 then .[0] else {requires_any:{requirements:.}} end)
    }] else [] end))
  });

# Demo behaviour
# Exchange the staff authorisation code and keep the browser session in signed cookies
def oauth($oidc):
  http_filter("envoy.filters.http.oauth2"; oauth_type; {
    config:{
      authorization_endpoint:$oidc.authorization_endpoint,
      token_endpoint:{uri:$oidc.token_endpoint, cluster:"_oidc", timeout:"2s"},
      redirect_uri:$oidc.redirect_uri,
      redirect_path_matcher:{path:{exact:"/staff/callback"}},
      signout_path:{path:{exact:"/staff/logout"}},
      auth_scopes:["openid"],
      auth_type:"BASIC_AUTH",
      use_refresh_token:false,
      credentials:{
        client_id:$oidc.client_id,
        token_secret:{name:"client-secret"},
        hmac_secret:{name:"cookie-secret"}
      }
    }
  });

# Demo behaviour
# Add a visible confirmation when MLServer returns an empty readiness success
def staff_ready_page:
  http_filter("envoy.filters.http.lua"; "envoy.extensions.filters.http.lua.v3.Lua"; {
    source_codes:{staff_ready:{inline_string:"
      function envoy_on_response(response)
        local headers = response:headers()
        if headers:get(':status') ~= '200' then return end

        local body = response:body(true)
        if body:length() ~= 0 then return end

        body:setBytes([[<!doctype html>
<html lang='en-GB'>
<meta charset='utf-8'>
<title>Staff sign-in complete</title>
<h1>Signed in as staff</h1>
<p>The model is ready.</p>
</html>]])
        headers:replace('content-type', 'text/html')
        headers:replace('cache-control', 'no-store')
      end
    "}}
  });

# Demo support
# The two worker addresses and the identity provider are installed at startup
def bootstrap($oidc):
{
  node:{id:"gateway", cluster:"mlops-demo"},
  admin:{
    address:{socket_address:{address:"0.0.0.0", port_value:9901}},
    allow_paths:[{exact:"/config_dump"}]
  },
  dynamic_resources:{lds_config:{path_config_source:{path:($runtime + "/xds/lds.json")}}},
  static_resources:{
    secrets:[
      {name:"client-secret", generic_secret:{secret:{filename:"/secrets/client-secret"}}},
      {name:"cookie-secret", generic_secret:{secret:{filename:"/secrets/cookie-secret"}}}
    ],
    clusters:(
      # Demo support
      # Dial the Compose service while retaining the same issuer URL and HTTP authority for every caller
      [(cluster("_oidc"; [endpoint($oidc.host; $oidc.port)]) +
        (if $oidc.tls then {
          transport_socket:{
            name:"envoy.transport_sockets.tls",
            typed_config:{
              "@type":"type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext",
              sni:$oidc.host,
              common_tls_context:{validation_context:{
                trusted_ca:{filename:"/etc/ssl/certs/ca-certificates.crt"},
                match_typed_subject_alt_names:[{san_type:"DNS", matcher:{exact:$oidc.host}}]
              }}
            }
          }
        } else {} end))] +
      [cluster("inference"; [endpoint("worker-a"; 8080), endpoint("worker-b"; 8080)])]
    )
  }
};

def listener($oidc; $desired):
  (["remote"] + (if ($desired.jwt_issuers | length) > 0 then ["local"] else [] end)) as $modes |
  (model_routes(["staff"]; $desired.models) + [
    {match:{path:"/staff/callback"}, direct_response:{status:404}},
    {match:{path:"/staff/logout"}, direct_response:{status:404}}
  ]) as $staff_routes |
  {
    name:"https",
    address:{socket_address:{address:"0.0.0.0", port_value:8443}},
    filter_chains:[{
      transport_socket:{
        name:"envoy.transport_sockets.tls",
        typed_config:{
          "@type":"type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
          common_tls_context:{tls_certificates:[{
            certificate_chain:{filename:"/secrets/localhost.crt"},
            private_key:{filename:"/secrets/localhost.key"}
          }]}
        }
      },
      filters:[http_filter("envoy.filters.network.http_connection_manager";
        "envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager"; {
        stat_prefix:"gateway",
        normalize_path:true,
        path_with_escaped_slashes_action:"REJECT_REQUEST",
        request_timeout:"5s",
        route_config:{
          name:"inference",
          virtual_hosts:[{
            name:"gateway",
            domains:["*"],
            request_headers_to_remove:["authorization", "cookie"],
            routes:(staff_host_redirects($oidc; $staff_routes) + $staff_routes + model_routes($modes; $desired.models) + [
              {match:{path:"/ready"}, direct_response:{status:200}} + without_oauth,
              {match:{prefix:"/"}, direct_response:{status:404}} + without_oauth
            ])
          }]
        },
        http_filters:[
          # Demo behaviour
          # Bound request rate and size at the gateway before sending work to MLServer
          http_filter("envoy.filters.http.local_ratelimit"; "envoy.extensions.filters.http.local_ratelimit.v3.LocalRateLimit"; {
            stat_prefix:"inference_rate",
            token_bucket:{max_tokens:30, tokens_per_fill:10, fill_interval:"1s"},
            filter_enabled:{default_value:{numerator:100, denominator:"HUNDRED"}},
            filter_enforced:{default_value:{numerator:100, denominator:"HUNDRED"}}
          }),
          http_filter("envoy.filters.http.buffer"; "envoy.extensions.filters.http.buffer.v3.Buffer"; {max_request_bytes:16384}),
          oauth($oidc),
            jwt($oidc; ($desired.remote_audience // $desired.oidc.audience); $desired.jwt_issuers),
          staff_ready_page,
          http_filter("envoy.filters.http.router"; "envoy.extensions.filters.http.router.v3.Router"; {})
        ]
      })]
    }]
  };

$platform[0].oidc as $oidc |
if $kind == "bootstrap" then
  bootstrap($oidc)
else
  "type.googleapis.com/envoy.config.listener.v3.Listener" as $type |
  {type_url:$type, resources:[{"@type":$type} + listener($oidc; .)]}
end
