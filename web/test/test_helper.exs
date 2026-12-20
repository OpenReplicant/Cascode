Application.put_env(:phoenix, :json_library, JSON)
Application.put_env(:cascode_web, CascodeWeb.Test.HostEndpoint, [])
Logger.configure(level: :warning)
ExUnit.start()
