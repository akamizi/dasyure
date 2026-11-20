with Ada.Calendar;

private with Ada.Containers.Indefinite_Hashed_Maps;
private with Ada.Strings.Hash;

--  When a purge row whose run ended incomplete is tried again.  Its
--  consecutive incomplete runs are counted, and it waits the delay the
--  queue gives its own retries -- the Fibonacci number of the count, in
--  minutes (Stabbypossum_Queue_Worker_Helpers.Retry_Delay_Seconds) --
--  from the end of its last run, never more than six hours.  A run that
--  completes forgets the row.
--
--  A State is a variable of the one task that runs the purges and is
--  handed to it: nothing here is shared, and a restart starts again
--  from no failures, which tries every pending row at once.
package Stabbypossum_Purge_Backoff is

   Max_Delay_Seconds : constant Natural := 6 * 60 * 60;

   type State is private;

   --  The name of a row in a State: its table and its target.
   function Row_Key (Instance : Boolean; UID, Target : String) return String is
     ((if Instance then "instance " else "user " & UID & " ") & Target);

   --  True when the row named Key has no incomplete run counted, or its
   --  wait is over at Now.
   function Due
     (S : State; Key : String; Now : Ada.Calendar.Time) return Boolean;

   --  The consecutive incomplete runs counted for Key.
   function Failures (S : State; Key : String) return Natural;

   --  The wait after Count consecutive incomplete runs.
   function Delay_After (Count : Natural) return Natural
     with Post => Delay_After'Result <= Max_Delay_Seconds;

   --  A run of Key ended incomplete at Now: one more failure, and the
   --  wait before the next run, in seconds.
   procedure Note_Incomplete
     (S             : in out State;
      Key           : String;
      Now           : Ada.Calendar.Time;
      Delay_Seconds : out Natural);

   --  A run of Key completed: the row is forgotten.
   procedure Note_Complete (S : in out State; Key : String);

   --  Forgets every row for which Pending is False: a row removed by
   --  hand, or purged, is not kept for ever.
   procedure Retain
     (S       : in out State;
      Pending : not null access function (Key : String) return Boolean);

private

   type Entry_State is record
      Failures : Natural := 0;
      Next_Due : Ada.Calendar.Time;
   end record;

   package Entry_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Entry_State,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   type State is record
      Rows : Entry_Maps.Map;
   end record;

end Stabbypossum_Purge_Backoff;
