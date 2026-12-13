local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local hunks = require("quill.hunks")
local q = require("quill")

local original = { "one", "same", "two", "last", "three" }
local proposed = { "ONE", "same", "TWO", "last", "THREE" }

H.test("a selection follow-up keeps only exact decisions, including moved output rows", function()
  local hs = hunks.compute(original, proposed)
  hs[1].status, hs[2].status, hs[3].status = "accepted", "rejected", "accepted"
  local next_proposal = { "changed", "more", "same", "TWO", "last", "THREE" }
  local updated = hunks.reconcile(original, proposed, hs, next_proposal)
  H.eq({ "pending", "rejected", "accepted" }, vim.tbl_map(function(h) return h.status end, updated))
  H.eq({ "one", "same", "two", "last", "THREE" }, hunks.merge(original, next_proposal, updated))
end)

H.test("refining a hunk can shrink, expand or remove an insertion or deletion", function()
  local inputs = {
    { "new", "one", "same", "TWO", "last", "three" },
    { "same", "TWO", "last", "three" },
    { "ONE", "same", "TWO", "last", "three" },
  }
  for _, input in ipairs(inputs) do
    local hs = hunks.compute(original, input)
    hs[2].status = "accepted"
    for _, replacement in ipairs({ {}, { "one" }, { "edited", "more" } }) do
      local out, next_hs = hunks.refine(original, input, hs, 1, replacement)
      H.eq("accepted", next_hs[#next_hs].status)
      H.eq({ "one", "same", "TWO", "last", "three" }, hunks.merge(original, out, next_hs))
      for _, h in ipairs(next_hs) do
        h.status = "accepted"
      end
      H.eq(out, hunks.merge(original, out, next_hs))
      H.eq(2, #hs, "prior proposal is untouched")
    end
  end
end)

H.test("refinement respects a pure insertion at EOF", function()
  local hs = hunks.compute({ "x" }, { "x", "new" })
  local next_lines, next_hs = hunks.refine({ "x" }, { "x", "new" }, hs, 1, { "a", "b" })
  H.eq({ "x", "a", "b" }, next_lines)
  H.eq(hunks.compute({ "x" }, next_lines), next_hs)
end)

local function start(responses)
  local seen = {}
  q.setup({
    provider = "mock",
    providers = {
      mock = {
        chunk_size = 100,
        interval_ms = 2,
        response = function(req)
          seen[#seen + 1] = req
          return responses[#seen] or table.concat(proposed, "\n")
        end,
      },
    },
  })
  H.buffer(original)
  q.start(1, #original, { instruction = "uppercase" })
  H.wait_phase("reviewing")
  return seen
end

H.test("F refines only the pending change and preserves earlier decisions in one undo", function()
  local seen = start({ [2] = "first\nsecond" })
  H.keys("ar")
  H.keys("Fsplit it<CR>")
  H.wait_phase("reviewing")
  local s = q.get_session()
  H.eq("refine", seen[2].mode)
  H.eq({ "THREE" }, seen[2].selection)
  H.eq("split it", seen[2].instruction)
  H.eq("accepted", s.hunks[1].status)
  H.eq("rejected", s.hunks[2].status)
  H.eq(3, s.current)
  H.eq(original, H.lines())
  H.keys("a")
  H.eq({ "ONE", "same", "two", "last", "first", "second" }, H.lines())
  H.keys("u")
  H.eq(original, H.lines())
end)

H.test("u reopens decisions in reverse order until the review ends", function()
  start({})
  H.keys("aru")
  H.eq(2, q.get_session().current)
  H.eq("pending", q.get_session().hunks[2].status)
  H.keys("u")
  H.eq(1, q.get_session().current)
  H.eq("pending", q.get_session().hunks[1].status)
  H.keys("u")
  H.eq(original, H.lines())
  H.keys("R")
  H.eq(nil, q.get_session())
end)

H.test("a refinement that restores the original never auto-applies other changes", function()
  start({ [2] = "three" })
  H.keys("ar")
  q.refine("restore")
  H.wait_phase("reviewing")
  H.eq(original, H.lines())
  H.keys("A")
  H.eq({ "ONE", "same", "two", "last", "three" }, H.lines())
end)

H.test("the next whole follow-up sees the complete revised proposal", function()
  local seen = start({ [2] = "revised", [3] = "ONE\nsame\nrevised\nlast\nagain" })
  H.keys("a")
  q.refine("update two")
  H.wait_phase("reviewing")
  q.followup("also update three")
  H.wait_phase("reviewing")
  local messages = seen[3].messages
  H.eq("ONE\nsame\nrevised\nlast\nTHREE", messages[#messages - 1].content)
  H.eq("accepted", q.get_session().hunks[1].status)
  H.eq(2, q.get_session().current)
  H.keys("A")
  H.eq({ "ONE", "same", "revised", "last", "again" }, H.lines())
end)

H.finish()
