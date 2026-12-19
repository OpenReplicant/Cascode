# The app starts here, not before the tests (mix.exs runs `test --no-start`), so each run begins with an empty ledger.
File.rm(Application.fetch_env!(:cascode, :ledger_path))
{:ok, _} = Application.ensure_all_started(:cascode)
ExUnit.start()
