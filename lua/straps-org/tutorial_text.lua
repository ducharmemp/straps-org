return [==[
#+TITLE: Tutorial for straps-org
#+CATEGORY: tutorial
#+TODO: TODO | DONE
#+STARTUP: showall logdone nologdrawer

This is your own copy. Change what you like in it.

A heading with "to do" at the right edge is an exercise. Do its steps and
compare with "You see". ~<CR>~ is Enter, ~<Space>~ is the space bar, and
~<C-c>~ is Ctrl and ~c~. If Neovim says "Press ENTER", press ~<CR>~.

~u~ takes a change back. If a key does nothing, press ~<Esc>~ and go back to
the title of the exercise with ~{previous_heading}~.

Press ~{next_heading}~ and then ~zt~ now.

* Part 1: Org basics
In the tutorial, the agenda, notes and the list for moving a heading use
only this file. Elsewhere, they use your own Org files.

Press ~{next_exercise}~ to go to the first exercise, and ~zt~ to move it to the top.

* TODO Change a state
The state is at the right edge: "to do".

1. At the heading, press ~{done}~.

You see "done" at the right edge, and "finished today" with the time below
the heading. ~{done}~ again removes the state, and once more brings "to do"
back. Stop at "done", and go on with ~{next_exercise}~ and ~zt~.

End the other exercises with ~{done}~, ~{next_exercise}~ and ~zt~. The cursor
must be at the title of the exercise.

* TODO Set a date
1. At the heading, press ~{deadline}~. A calendar opens.
2. Type ~+3d~ and press ~<CR>~.

You see "due in 3 days" below the heading. To change the date, press
~{deadline}~ again and type the new date. It replaces the old one.

~{prefix}~ alone shows a list of all keys that follow it. ~<Esc>~ closes
the list.

* TODO Look at the agenda
DEADLINE: {today}
The agenda is a list of tasks by date. This heading has a date already.
~q~ closes the agenda again.

1. Press ~{agenda}~ and then ~a~.

You see the days of a week, and this heading below today.

* TODO Write a note from anywhere
1. Save the file with ~:w<CR>~, so that the note is saved too.
2. Press ~{capture}~ and then ~t~. A small window opens.
3. Type ~Water the plants~ and press ~<Esc>~.
4. Press ~<C-c><C-c>~ to keep the note.

You see the new task below "Notes from anywhere". ~<C-c><C-k>~ in the
small window closes it without keeping the note.

Elsewhere, the note goes to the file of the option =notes=.

** Notes from anywhere

* TODO Move a heading
1. Press ~{next_heading}~. The cursor must be at "Buy seeds".
2. Press ~{refile}~. A list of headings opens.
3. Type ~Garden~ and press ~<CR>~.

You see "Buy seeds" below "Garden", one level deeper. The cursor is at
"Kitchen".

4. Press ~{previous_heading}~ once to go back to the title.

** TODO Buy seeds
** Kitchen
** Garden

* Part 2: Tables and code
Press ~{next_exercise}~ and then ~zt~.

* TODO Calculate a table
| item  | price | count | sum |
|-------+-------+-------+-----|
| paper |     4 |     3 |     |
| ink   |    12 |     2 |     |

1. Press ~/^| ink<CR>~ and then ~$~ to go to the empty cell of that row.
2. Press ~{edit}~, type ~=$2*$3~ and press ~<CR>~.

You see 12 and 24 in the column "sum". In the formula, =$2= is the second
column, the price, and =$3= is the third, the count. The formula is in the
line =#+TBLFM= below the table.

To change a number, go to it, press ~{change}~, type the new one and press
~<CR>~. Then ~{update}~ calculates the table again.

3. The cursor is in the table. Press ~{previous_heading}~ once to go back to
   the title.

* TODO See properties in columns
:PROPERTIES:
:COLUMNS: %20ITEM(Task) %TODO %Effort(Time){:}
:Effort_ALL: 0:30 1:00 2:00 3:00
:END:
The two headings below have the property =Effort=, the planned time. The
view covers this text, so read all four steps first.

1. At the heading, press ~{columns}~. You see a row for each heading, and
   the sum 1:30 in the first one.
2. Press ~j~, then ~$~ to go to the time of "Paint the wall".
3. Press ~n~ for the next value. You see 2:00 there and the sum 2:30.
   (~p~ goes back to the value before.)
4. Press ~q~ to come back.

~g?~ in the view lists its keys.

** TODO Paint the wall
:PROPERTIES:
:Effort: 1:00
:END:
** TODO Clean the brushes
:PROPERTIES:
:Effort: 0:30
:END:

* TODO Run a source block
This needs the program =bash=. Skip it if you do not have it.

#+begin_src bash
echo "There are $((24 * 60)) minutes in a day"
#+end_src

1. Press ~/^echo<CR>~ to go into the block.
2. Press ~{run_block}~. A question shows the text that runs.
3. Press ~y~. If the question has more text, it shows the next part. Press
   ~y~ until it closes.

You see "There are 1440 minutes in a day" below the block. The cursor is in
the block.

4. Press ~{previous_heading}~ once to go back to the title.

* Part 3: Agents
This part needs Straps and an account at a provider of models. Without
them, read it or skip it: ~/^[*] The end<CR>~.

The first exercise sends nothing. The other three *cost tokens*. They start
four agents, and one of them works twice. An agent stops each time after the
answer that passes 200000 tokens, so together they can use a little more
than 1000000.

These three send to your provider: the text that the question shows, and
the system prompt of Straps. That prompt has the path of your working
directory, the names of the files and folders in it, and the text of
your files AGENTS.md and CLAUDE.md: from there, the folders above, your
home folder and the folder =straps= of your Neovim configuration. It
also has the files of the Straps option =instructions_files=. An agent
may read your Org files without a question, and what it reads is sent
too.

Press ~{next_exercise}~ and then ~zt~.

* TODO Limit an agent
Limits are properties of a heading. =TOOLS= names the tools that its
agent may use. =BUDGET= is the number of tokens after which it stops.

1. At the heading, press ~{property}~. A list shows what is set, and
   ~1<CR>~ takes "another property". Type ~TOOLS org_read org_update<CR>~.
2. Press ~{property}~ and ~1<CR>~ again, and type ~BUDGET 200000<CR>~.
3. Save the file with ~:w<CR>~. The heading looks the same, because
   properties are hidden.
4. Press ~{agent_assign}~. A question opens.

You see the tools, the budget and the start of the first message to the
agent. The line with =!= says that this file lies outside your working
directory. This is expected.

5. Press ~n~. The question closes, and nothing is sent.

* TODO Give a heading to an agent
:PROPERTIES:
:TOOLS: org_read org_update
:BUDGET: 200000
:END:
Task for the agent: use org_update once and give this heading a note of
one short sentence that says what Org files are good for. Change nothing
else.

1. Save the file with ~:w<CR>~.
2. At the heading, press ~{agent_assign}~. Read the question and press ~y~
   until it closes. Now an agent works, and this costs tokens.
3. Wait until a small window at the top says "allow org_update". Press
   ~zz~, read the request below the heading and press ~{agent_allow}~{leader_note}.
   You see the note below the heading.
4. Stay at the title until it says "finished". Then press ~{done}~, and save
   the file with ~:w<CR>~.

If another window opens in step 3, read the request there and press ~y~. Do
not press ~a~ or ~l~, which allow later requests too.

The plugin straps-classifier, if you use it, checks what agents want to do.
It can refuse a request before you are asked, and then no window opens. If the
agent finishes and no note is there, open its session with ~{agent_open}~ and
read why.

~{agent_deny}~ says no, and ~{agent_stop}~ stops an agent. ~{agent_open}~ shows its
session, and ~<C-w>c~ closes that window.

* TODO Check the work of an agent
:PROPERTIES:
:TOOLS: org_read org_update
:BUDGET: 200000
:END:
A check is a source block that runs after an agent has set its heading to
DONE. If it fails, the heading goes back to "to do". This check needs the
program =bash=. It passes if the line "Approved" says yes, so it fails
first, and the agent works twice. *Both times cost tokens*. If a request
changes this line, say no with ~{agent_deny}~. If step 3 opens a window,
press ~y~ there. Do step 3 for each new request. If no request comes,
straps-classifier may have refused it: ~{agent_open}~ at "Name a fruit" shows
why.

To stop early, go to "Name a fruit". ~{agent_stop}~ stops an agent at work,
and ~{agent_plan_end}~ ends the plan. To do step 2 again after that, release the
heading with ~{agent_release}~.

1. Save the file with ~:w<CR>~.
2. Press ~/^[*].* fruit<CR>~ and ~{agent_plan}~. Read the question and press
   ~y~ until it closes. Lines with =!= and "Not here" are expected.
3. When the small window comes, press ~/^[*].* fruit<CR>~ and ~zz~. Read
   the request and press ~{agent_allow}~.
4. After "its check failed", press ~{run_output}~. A window shows "Approved:
   no", the output of the check. Press ~<C-w>j~ and then ~q~ to close it.
5. Press ~/^Approved<CR>~ and ~zz~. The next steps are there.
After step 7 or "ended without DONE": ~{agent_continue}~, ~y~, and step 3 again.
When the plan is finished, press ~{previous_heading}~ to go back to the title.
** TODO Name a fruit
:PROPERTIES:
:CHECK: approved
:END:
Use org_update once: write the name of one fruit below this heading and set
the heading to DONE, also if the line "Approved" says no. The user changes
that line later, and the check decides. Do not change that line. If a
fruit is there already, change only the state.

** Approval
6. At "Approved", press ~:s/no/yes/<CR>~, and save with ~:w<CR>~.

Approved: no

7. Press ~/^[*].* fruit<CR>~ and ~zz~. The line with "After step 7" above
   the heading has the next keys. The question shows the output that the
   agent gets. This time the check passes.

#+NAME: approved
#+begin_src sh
grep "^Approved:" tutorial.org
grep -q "^Approved: yes" tutorial.org
#+end_src

The property =CHECK= of "Name a fruit" has the name of this block, and only
exit code 0 passes. In your own file, write =CHECK= into the drawer
directly below a heading that has a state and a =BUDGET=, and put the block
under a heading of its own. If you set DONE yourself, the plan goes on
without the check.

* TODO Run a plan
:PROPERTIES:
:TOOLS: org_read org_update
:BUDGET: 200000
:END:
The two headings below are a plan with two steps. The second one has the
property =DEPENDS= with the word =previous=, so it waits for the first.
Each gets an agent of its own, with the limits of this heading. Both cost
tokens. If the plan stops early, the heading with =◆= names the reason and
the key that helps. If straps-classifier refuses a request, no window
opens, and ~{agent_open}~ at the heading of the step shows why.

1. Save the file with ~:w<CR>~.
2. At the heading, press ~{agent_plan}~. Read the question and press ~y~
   until it closes.
3. Press ~{next_heading}~ to go to "Name a bird". When the small window comes,
   allow the request as before: ~zz~, then ~{agent_allow}~.
4. After "done", the second heading starts in a few seconds. Go there with
   ~{next_heading}~, and allow the request there too: ~zz~, then ~{agent_allow}~.

** TODO Name a bird
Write the name of one bird below this heading, and nothing else.

** TODO Name its colour
:PROPERTIES:
:DEPENDS: previous
:END:
Read the bird of the first step. Write its colour in one word below this
heading, and nothing else.

* The end
When the plan is finished, press ~{previous_heading}~ twice at "Name its colour" to
go back to the title of the exercise.

Save the file with ~:w<CR>~ and close it with ~:bdelete<CR>~.

~:Org tutorial<CR>~ opens it again. You can continue or start again, and
~/^[*] TODO <CR>~ goes to the next open exercise.

Next, make a file of your own. ~:help straps-org-first-steps<CR>~ says how,
and ~:help straps-org-keys<CR>~ lists all keys.
]==]
