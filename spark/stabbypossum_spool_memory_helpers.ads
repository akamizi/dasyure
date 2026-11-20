--  The rule the spool journal is replayed by (doc/spool-memory.md).
--
--  The fast states are kept in memory -- tmp, ingress, validation,
--  ready, the eight lanes egress-0 .. egress-7, local -- and every move
--  into, inside or out of them is one line of the journal.  At start-up the lines of each message are folded through
--  Step, in order, from "absent": what the fold ends in is where the
--  message is.  A line is applied only if the table allows its move:
--  V2_Transition_Allowed, unchanged, in Stabbypossum_Spool_Helpers.
--
--  What a message can be, for the replay:
--    Absent     no live line names it (never seen here, or ended);
--    In_Memory  in one memory state, State;
--    Leaving    its Gone line is written: it is going, or has gone,
--               into the folder State, through its staging file.  When
--               State is a memory state, a line an earlier release
--               wrote, that folder is the state's legacy folder, which
--               its worker drains.
with Stabbypossum_Spool_Helpers; use Stabbypossum_Spool_Helpers;

package Stabbypossum_Spool_Memory_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_Memory (State : V2_Spool_State) return Boolean is
     (State in V2_Tmp | V2_Ingress | V2_Validation | V2_Ready
              | V2_Egress_State | V2_Local)
     with Global => null;

   --  Unseen: no line about the message read yet.  The journal drops a
   --  segment once every record in it, and in every older one, has been
   --  superseded, so the first line read about a message may follow
   --  lines that are gone: a record line (enter, move, checkpoint,
   --  rewrite, gone) carries all a message is, and is taken as it says,
   --  its move still judged by the table; an end or a done ends it.
   type Where_Kind is (Unseen, Absent, In_Memory, Leaving);

   type Slot is record
      Where : Where_Kind := Unseen;
      State : V2_Spool_State := V2_Tmp;
   end record;

   Empty_Slot : constant Slot := (Where => Unseen, State => V2_Tmp);

   --  A message in memory is in a memory state; one leaving is going to
   --  a folder, which for a memory state is its legacy folder.
   function Well_Formed (S : Slot) return Boolean is
     (case S.Where is
        when Unseen | Absent | Leaving => True,
        when In_Memory => Is_Memory (S.State))
     with Global => null;

   --  The lines.
   --    Enter_Line       from a folder into a memory state: the source
   --                     worker wrote it, then removed its file;
   --    Move_Line        from one memory state to another;
   --    Checkpoint_Line  "it is in this memory state", written by the
   --                     start-up compaction and by a legacy folder of
   --                     the same state taken into memory: not a move;
   --    Rewrite_Line     new content for a message, in the state it is
   --                     in: not a move;
   --    Gone_Line        from a memory state to a folder: written once
   --                     the staging file is on the disk, before the
   --                     staging file is renamed into the folder;
   --    End_Line         from a memory state to a final state that keeps
   --                     no file;
   --    Done_Line        the staging file of a Gone line is renamed;
   --    Publish_Line     a new message, published into tmp: an entry,
   --                     not a move -- the table has no edge into tmp.
   --
   --  Enter and Gone are read by what they say, not by what the states
   --  are now: a journal of an earlier release has an Enter from tmp's
   --  folder and a Gone into a lane's folder, written when those states
   --  were folders.  The running server writes neither.
   type Line_Kind is
     (Enter_Line, Move_Line, Checkpoint_Line, Rewrite_Line, Gone_Line,
      End_Line, Done_Line, Publish_Line);

   type Event is record
      Kind   : Line_Kind;
      From   : V2_Spool_State;
      To     : V2_Spool_State;
      Reason : V2_Transition_Reason;
   end record;

   function Allowed (S : Slot; E : Event) return Boolean is
     (case E.Kind is
        when Enter_Line =>
          --  From a folder; a message known to be leaving into a folder
          --  can only come back from that folder.
          Is_Memory (E.To)
          and then S.Where /= In_Memory
          and then (if S.Where = Leaving then E.From = S.State)
          and then V2_Transition_Allowed (E.From, E.To, E.Reason),
        when Move_Line =>
          (S.Where = Unseen
           or else (S.Where = In_Memory and then E.From = S.State))
          and then Is_Memory (E.From)
          and then Is_Memory (E.To)
          and then V2_Transition_Allowed (E.From, E.To, E.Reason),
        when Checkpoint_Line =>
          Is_Memory (E.To),
        when Rewrite_Line =>
          (S.Where = Unseen
           or else (S.Where = In_Memory and then E.From = S.State))
          and then Is_Memory (E.To)
          and then E.To = E.From,
        when Gone_Line =>
          (S.Where = Unseen
           or else (S.Where = In_Memory and then E.From = S.State))
          and then Is_Memory (E.From)
          and then V2_Transition_Allowed (E.From, E.To, E.Reason),
        when End_Line =>
          (S.Where = Unseen
           or else (S.Where = In_Memory and then E.From = S.State))
          and then Is_Memory (E.From)
          and then E.To in V2_Final_State
          and then V2_Transition_Allowed (E.From, E.To, E.Reason),
        when Done_Line =>
          S.Where in Unseen | Leaving,
        when Publish_Line =>
          S.Where = Unseen
          and then E.From = V2_Tmp
          and then E.To = V2_Tmp)
     with Global => null;

   function Applied (S : Slot; E : Event) return Slot is
     (case E.Kind is
        when Enter_Line | Move_Line | Checkpoint_Line | Rewrite_Line
           | Publish_Line =>
          (Where => In_Memory, State => E.To),
        when Gone_Line =>
          (Where => Leaving, State => E.To),
        when End_Line =>
          (Where => Absent, State => E.To),
        when Done_Line =>
          (Where => Absent, State => S.State))
     with Global => null, Pre => Allowed (S, E);

   --  One line: applied if the table allows it, refused otherwise, and a
   --  refused line changes nothing.
   procedure Step (S : in out Slot; E : Event; Accepted : out Boolean)
     with
       Global => null,
       Pre    => Well_Formed (S),
       Post   =>
         Accepted = Allowed (S'Old, E)
         and then S = (if Accepted then Applied (S'Old, E) else S'Old)
         and then Well_Formed (S);

   --  Where the lines put a message, as the start-up reads it: in the
   --  queue of a memory state (it is queued there), or a file in the
   --  folder of a state (its staging file renamed in; nothing queued),
   --  or nowhere.
   function In_Queue (S : Slot; Q : V2_Spool_State) return Boolean is
     (S.Where = In_Memory and then S.State = Q)
     with Global => null;

   function In_Folder (S : Slot; Q : V2_Spool_State) return Boolean is
     (S.Where = Leaving and then S.State = Q)
     with Global => null;

   --  In one queue, or one folder, or nowhere: never two queues, never
   --  two folders, never a queue and a folder.
   procedure Lemma_One_State (S : Slot)
     with
       Ghost,
       Global => null,
       Post =>
         (for all Q1 in V2_Spool_State =>
            (for all Q2 in V2_Spool_State =>
               (if In_Queue (S, Q1) and then In_Queue (S, Q2)
                then Q1 = Q2)
               and then
               (if In_Folder (S, Q1) and then In_Folder (S, Q2)
                then Q1 = Q2)
               and then
               not (In_Queue (S, Q1) and then In_Folder (S, Q2))));

   --  A publish puts a message in tmp's queue and nowhere else.
   procedure Lemma_Publish_Into_Tmp
     with
       Ghost,
       Global => null,
       Post =>
         (for all W in Where_Kind =>
            (for all F in V2_Spool_State =>
               (for all T in V2_Spool_State =>
                  (for all R in V2_Transition_Reason =>
                     (if Allowed ((Where => W, State => F),
                                  (Kind => Publish_Line, From => F,
                                   To => T, Reason => R))
                      then In_Queue
                             (Applied ((Where => W, State => F),
                                       (Kind => Publish_Line, From => F,
                                        To => T, Reason => R)),
                              V2_Tmp)
                           and then
                           (for all Q in V2_Spool_State =>
                              (if Q /= V2_Tmp then
                                 not In_Queue
                                   (Applied ((Where => W, State => F),
                                             (Kind => Publish_Line,
                                              From => F, To => T,
                                              Reason => R)), Q)))
                           and then
                           (for all Q in V2_Spool_State =>
                              not In_Folder
                                (Applied ((Where => W, State => F),
                                          (Kind => Publish_Line, From => F,
                                           To => T, Reason => R)), Q)))))));

   --  No line but a publish or a checkpoint puts a message into tmp
   --  from elsewhere: every move is the table's, and the table has no
   --  edge into tmp (Lemma_Only_Tmp_Is_Initial).
   procedure Lemma_Nothing_Moves_Into_Tmp
     with
       Ghost,
       Global => null,
       Post =>
         (for all K in Line_Kind =>
            (for all W in Where_Kind =>
               (for all F in V2_Spool_State =>
                  (for all T in V2_Spool_State =>
                     (for all R in V2_Transition_Reason =>
                        (if K in Enter_Line | Move_Line | Gone_Line
                                 | End_Line
                           and then Allowed
                             ((Where => W, State => F),
                              (Kind => K, From => F, To => T, Reason => R))
                         then T /= V2_Tmp))))));

   --  Every line but a checkpoint or a done is applied only when
   --  V2_Transition_Allowed holds for its move; such a move out of a
   --  lane's folder that lands in a lane lands in the same lane.  So the
   --  replay keeps a message in its lane.
   procedure Lemma_Replay_Keeps_The_Lane
     with
       Ghost,
       Global => null,
       Post =>
         (for all F in V2_Spool_State =>
            (for all T in V2_Spool_State =>
               (for all R in V2_Transition_Reason =>
                  (if F in V2_Egress_State | V2_Deferred_State
                     and then T in V2_Egress_State | V2_Deferred_State
                     and then V2_Transition_Allowed (F, T, R)
                   then V2_Lane_Of (T) = V2_Lane_Of (F)))));

   --  A line the replay applies, other than a checkpoint or a done, is
   --  a move the table allows.
   procedure Lemma_Applied_Lines_Are_Allowed_Moves
     with
       Ghost,
       Global => null,
       Post =>
         (for all K in Line_Kind =>
            (for all W in Where_Kind =>
               (for all F in V2_Spool_State =>
                  (for all T in V2_Spool_State =>
                     (for all R in V2_Transition_Reason =>
                        (if K not in Checkpoint_Line | Rewrite_Line | Done_Line
                                   | Publish_Line
                           and then Allowed
                             ((Where => W, State => F),
                              (Kind => K, From => F, To => T, Reason => R))
                         then V2_Transition_Allowed (F, T, R)))))));

   type Event_List is array (Positive range <>) of Event;

   --  The replay of one message's lines, in order, from Unseen.
   procedure Fold
     (Events   : Event_List;
      Result   : out Slot;
      Refused  : out Natural)
     with
       Global => null,
       Post   => Well_Formed (Result) and then Refused <= Events'Length;

end Stabbypossum_Spool_Memory_Helpers;
