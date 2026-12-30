@echo off
rem Smoke test for the LLM game tooling (lua world topic): info, selftest, a tiny run,
rem and a mark/sincemark roundtrip against the local server. Usage: bin\llm-smoke.cmd [port]
setlocal
cd /d "%~dp0\.."
if not "%~1"=="" set LUA_AGENT_PORT=%~1
set LUA_MJS=tools\lua_agent\lua.mjs

echo == info ==
node %LUA_MJS% info || goto fail

echo == selftest ==
node %LUA_MJS% call selftest || goto fail

echo == tiny run ==
node %LUA_MJS% -e "return 2 + 2" || goto fail

echo == mark / sincemark roundtrip ==
node %LUA_MJS% call mark || goto fail
node %LUA_MJS% call sincemark || goto fail

echo SMOKE OK
exit /b 0

:fail
echo SMOKE FAILED
exit /b 1
