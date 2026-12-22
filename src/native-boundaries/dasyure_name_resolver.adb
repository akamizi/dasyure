with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Unchecked_Deallocation;

with Dasyure_Log;

package body Dasyure_Name_Resolver is

   use type Ada.Real_Time.Time;

   Max_Host : constant := 255;

   --  Enough resolver tasks for the eight delivery lanes; more slots than
   --  tasks, so that callers queue while the tasks are busy and leave at
   --  the deadline when they stay busy.
   Resolvers : constant := 8;
   Slots     : constant := 32;
   subtype Slot_Index is Positive range 1 .. Slots;

   --  Free: nobody's.  Pending: a caller waits, no task has it yet.
   --  Taken: a task is resolving it for a caller who waits.  Abandoned: a
   --  task is resolving it, its caller has gone; the answer is dropped.
   --  Done: the answer waits for its caller.
   type Slot_State is (Free, Pending, Taken, Abandoned, Done);

   type Slot is record
      State  : Slot_State := Free;
      Ticket : Natural := 0;
      Host   : String (1 .. Max_Host);
      Length : Natural := 0;
      Result : Answer;
      Spare  : Boolean := False;
   end record;
   type Slot_Array is array (Slot_Index) of Slot;

   protected Board is
      --  A slot for Host; blocks while every slot is in use.
      entry Submit (Host : String; Id : out Slot_Index);
      --  As Submit for a spare caller: waits while every slot is in use
      --  or Spare_Max spare names are held.
      entry Submit_Spare (Host : String; Id : out Slot_Index);
      --  The oldest pending name; blocks while there is none.
      entry Take (Id : out Slot_Index; Host : out String; Length : out Natural);
      procedure Complete (Id : Slot_Index; Result : Answer);
      entry Collect (Slot_Index) (Result : out Answer);
      procedure Abandon (Id : Slot_Index);
      --  A task with nothing to do leaves only while no name waits, and
      --  stops being counted in the same step; Hire then sees it gone.
      procedure Retire (Gone : out Boolean);
      procedure Lost;
      --  How many tasks to start so that Resolvers are alive.
      procedure Hire (Count : out Natural);
   private
      Live    : Natural := 0;
      Table   : Slot_Array;
      Free_N  : Natural := Slots;
      Waiting : Natural := 0;
      Next    : Natural := 0;
      Spare_N : Natural := 0;
   end Board;

   protected body Board is
      --  A slot goes back to Free here and nowhere else.
      procedure Release (Id : Slot_Index) is
      begin
         if Table (Id).Spare then
            Table (Id).Spare := False;
            Spare_N := Spare_N - 1;
         end if;
         Table (Id).State := Free;
         Free_N := Free_N + 1;
      end Release;

      entry Submit_Spare (Host : String; Id : out Slot_Index)
        when Free_N > 0 and then Spare_N < Spare_Max
      is
      begin
         Id := Slot_Index'First;
         for I in Table'Range loop
            if Table (I).State = Free then
               Id := I;
               exit;
            end if;
         end loop;
         Next := (if Next = Natural'Last then 0 else Next + 1);
         Table (Id).State := Pending;
         Table (Id).Ticket := Next;
         Table (Id).Length := Host'Length;
         Table (Id).Host (1 .. Host'Length) := Host;
         Table (Id).Result := (others => <>);
         Table (Id).Spare := True;
         Spare_N := Spare_N + 1;
         Free_N := Free_N - 1;
         Waiting := Waiting + 1;
      end Submit_Spare;

      entry Submit (Host : String; Id : out Slot_Index) when Free_N > 0 is
      begin
         Id := Slot_Index'First;
         for I in Table'Range loop
            if Table (I).State = Free then
               Id := I;
               exit;
            end if;
         end loop;
         Next := (if Next = Natural'Last then 0 else Next + 1);
         Table (Id).State := Pending;
         Table (Id).Ticket := Next;
         Table (Id).Length := Host'Length;
         Table (Id).Host (1 .. Host'Length) := Host;
         Table (Id).Result := (others => <>);
         Table (Id).Spare := False;
         Free_N := Free_N - 1;
         Waiting := Waiting + 1;
      end Submit;

      entry Take (Id : out Slot_Index; Host : out String; Length : out Natural)
        when Waiting > 0
      is
         Found : Natural := 0;
      begin
         for I in Table'Range loop
            if Table (I).State = Pending
              and then (Found = 0 or else Table (I).Ticket < Table (Found).Ticket)
            then
               Found := I;
            end if;
         end loop;
         Id := (if Found = 0 then Slot_Index'First else Found);
         Length := 0;
         if Found /= 0 then
            Table (Found).State := Taken;
            Waiting := Waiting - 1;
            Length := Table (Found).Length;
            Host (Host'First .. Host'First + Length - 1) :=
              Table (Found).Host (1 .. Length);
         end if;
      end Take;

      procedure Complete (Id : Slot_Index; Result : Answer) is
      begin
         case Table (Id).State is
            when Taken =>
               Table (Id).Result := Result;
               Table (Id).State := Done;
            when Abandoned =>
               Release (Id);
            when Free | Pending | Done =>
               null;
         end case;
      end Complete;

      entry Collect (for Id in Slot_Index) (Result : out Answer)
        when Table (Id).State = Done
      is
      begin
         Result := Table (Id).Result;
         Release (Id);
      end Collect;

      procedure Abandon (Id : Slot_Index) is
      begin
         case Table (Id).State is
            when Pending =>
               Waiting := Waiting - 1;
               Release (Id);
            when Done =>
               Release (Id);
            when Taken =>
               Table (Id).State := Abandoned;
            when Free | Abandoned =>
               null;
         end case;
      end Abandon;

      procedure Retire (Gone : out Boolean) is
      begin
         Gone := Waiting = 0;
         if Gone and then Live > 0 then
            Live := Live - 1;
         end if;
      end Retire;

      procedure Lost is
      begin
         if Live > 0 then
            Live := Live - 1;
         end if;
      end Lost;

      procedure Hire (Count : out Natural) is
      begin
         Count := Resolvers - Natural'Min (Live, Resolvers);
         Live := Natural'Max (Live, Resolvers);
      end Hire;
   end Board;

   --  libc's answer; any failure is a name that does not resolve.
   function Resolve_Now (Host : String) return Answer is
      use GNAT.Sockets;
      Hook : constant Fault_Hook := Before_Lookup;
      Got  : Answer;
   begin
      if Hook /= null then
         Hook (Host);
      end if;
      declare
         Infos : constant Address_Info_Array :=
           Get_Address_Info
             (Host, "", Family => Family_Unspec, Mode => Socket_Stream);
      begin
         for Info of Infos loop
            exit when Got.Count = Max_Addresses;
            if Info.Addr.Family in Family_Inet | Family_Inet6 then
               Got.Count := Got.Count + 1;
               Got.Addresses (Got.Count) := Info.Addr.Addr;
            end if;
         end loop;
      end;
      return Got;
   exception
      when others =>
         return (others => <>);
   end Resolve_Now;

   --  As in the fetch pool: made when a lookup needs them, gone after
   --  Idle_Exit with nothing to do, so a command-line run can end.
   Idle_Exit : constant Duration := 5.0;

   task type Resolver;
   type Resolver_Access is access Resolver;
   procedure Free is new Ada.Unchecked_Deallocation (Resolver, Resolver_Access);

   task body Resolver is
      Id     : Slot_Index := Slot_Index'First;
      Host   : String (1 .. Max_Host);
      Length : Natural := 0;
      Have   : Boolean;
      Gone   : Boolean;
   begin
      loop
         Have := False;
         select
            Board.Take (Id, Host, Length);
            Have := True;
         or
            delay Idle_Exit;
         end select;
         if Have then
            Board.Complete (Id, Resolve_Now (Host (1 .. Length)));
         else
            Board.Retire (Gone);
            exit when Gone;
         end if;
      end loop;
   exception
      when Error : others =>
         Board.Lost;
         Dasyure_Log.Error_XULF
           (Context => "dns.resolver", Event => "resolver-stopped",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/native-boundaries/dasyure_name_resolver.adb",
            Line    => 1,
            Site    => "xulf-2c8f5a17-9e4b-4d63-b1a0-6f3d7e2c9b58",
            Extra   =>
              Dasyure_Log.Field
                ("message", Ada.Exceptions.Exception_Message (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "message,retry");
   end Resolver;

   --  Room for a task that has retired but not yet ended next to the one
   --  that replaces it.
   type Resolver_Array is array (1 .. 2 * Resolvers) of Resolver_Access;

   --  Starts Count tasks; frees the ones that have ended.  A task stuck
   --  in libc has not ended, and keeps its place.
   protected Crew is
      procedure Start (Count : Natural; Left : out Natural);
   private
      Tasks : Resolver_Array := [others => null];
   end Crew;

   protected body Crew is
      procedure Start (Count : Natural; Left : out Natural) is
      begin
         Left := Count;
         for Item of Tasks loop
            if Item /= null and then Item'Terminated then
               Free (Item);
            end if;
            if Item = null and then Left > 0 then
               Item := new Resolver;
               Left := Left - 1;
            end if;
         end loop;
      end Start;
   end Crew;

   function Lookup (Host : String; Spare : Boolean := False) return Answer is
      Limit : constant Ada.Real_Time.Time :=
        Ada.Real_Time.Clock + Ada.Real_Time.To_Time_Span (Deadline);
      Late  : constant Answer := (Timed_Out => True, others => <>);
      Id    : Slot_Index;
      Got   : Answer;
      Count : Natural;
   begin
      if Host'Length = 0 or else Host'Length > Max_Host then
         return (others => <>);
      end if;
      if Spare then
         select
            Board.Submit_Spare (Host, Id);
         or
            delay until Limit;
            return Late;
         end select;
      else
         select
            Board.Submit (Host, Id);
         or
            delay until Limit;
            return Late;
         end select;
      end if;
      --  After the name is on the board: a task that retired before it
      --  is missing from Live, one that did not will find the name.
      Board.Hire (Count);
      if Count > 0 then
         declare
            Left : Natural := Count;
         begin
            Crew.Start (Count, Left);
            --  No room for them: not counted, so the next caller tries.
            for I in 1 .. Left loop
               Board.Lost;
            end loop;
         exception
            when Error : others =>
               for I in 1 .. Left loop
                  Board.Lost;
               end loop;
               Dasyure_Log.Error_XULF
                 (Context => "dns.resolver", Event => "resolver-not-started",
                  Reason  => Ada.Exceptions.Exception_Name (Error),
                  File    =>
                    "src/native-boundaries/dasyure_name_resolver.adb",
                  Line    => 3,
                  Site    => "xulf-4e9b2d61-7c3a-4f15-8b2e-1a6d9c4f7e30",
                  Extra   =>
                    Dasyure_Log.Field ("missing", Left)
                    & Dasyure_Log.Field
                      ("message", Ada.Exceptions.Exception_Message (Error))
                    & Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "missing,message,retry");
         end;
      end if;
      select
         Board.Collect (Id) (Got);
      or
         delay until Limit;
         Board.Abandon (Id);
         return Late;
      end select;
      return Got;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "dns.resolver", Event => "lookup-failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/native-boundaries/dasyure_name_resolver.adb",
            Line    => 2,
            Site    => "xulf-7a1e4c93-2b6d-4f08-9c5e-3d8b1f6a2e74",
            Extra   =>
              Dasyure_Log.Field ("host", Host)
              & Dasyure_Log.Field
                ("message", Ada.Exceptions.Exception_Message (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "host,message,retry");
         return (others => <>);
   end Lookup;

end Dasyure_Name_Resolver;
