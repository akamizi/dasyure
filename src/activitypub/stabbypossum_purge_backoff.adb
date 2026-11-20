with Stabbypossum_Queue_Worker_Helpers;

package body Stabbypossum_Purge_Backoff is

   use type Ada.Calendar.Time;

   function Due
     (S : State; Key : String; Now : Ada.Calendar.Time) return Boolean
   is
      Position : constant Entry_Maps.Cursor := S.Rows.Find (Key);
   begin
      return not Entry_Maps.Has_Element (Position)
        or else Now >= Entry_Maps.Element (Position).Next_Due;
   end Due;

   function Failures (S : State; Key : String) return Natural is
      Position : constant Entry_Maps.Cursor := S.Rows.Find (Key);
   begin
      if Entry_Maps.Has_Element (Position) then
         return Entry_Maps.Element (Position).Failures;
      end if;
      return 0;
   end Failures;

   function Delay_After (Count : Natural) return Natural is
     (Natural'Min
        (Stabbypossum_Queue_Worker_Helpers.Retry_Delay_Seconds (Count, 1),
         Max_Delay_Seconds));

   procedure Note_Incomplete
     (S             : in out State;
      Key           : String;
      Now           : Ada.Calendar.Time;
      Delay_Seconds : out Natural)
   is
      Count : constant Natural :=
        (if Failures (S, Key) = Natural'Last then Natural'Last
         else Failures (S, Key) + 1);
   begin
      Delay_Seconds := Delay_After (Count);
      S.Rows.Include
        (Key, (Failures => Count,
               Next_Due => Now + Duration (Delay_Seconds)));
   end Note_Incomplete;

   procedure Note_Complete (S : in out State; Key : String) is
   begin
      S.Rows.Exclude (Key);
   end Note_Complete;

   procedure Retain
     (S       : in out State;
      Pending : not null access function (Key : String) return Boolean)
   is
      Kept : Entry_Maps.Map;
   begin
      for Position in S.Rows.Iterate loop
         if Pending (Entry_Maps.Key (Position)) then
            Kept.Insert (Entry_Maps.Key (Position), Entry_Maps.Element (Position));
         end if;
      end loop;
      S.Rows := Kept;
   end Retain;

end Stabbypossum_Purge_Backoff;
