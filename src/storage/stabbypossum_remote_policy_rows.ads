--  The rows of the remote policy table, one file each.
--
--    policy/<md5 host>.json                  the admin's rows on instances
--    user/<uid>/policy/<md5 actor>.json      a user's rows on remote users
--
--  A row names its target (a host, or an actor URL, as the caller
--  normalized it), the flag by its UUID, and where it came from; a
--  row written before the UUIDs named the flag, and is read as well.  A user row
--  holds only between that remote account and that local user.  The
--  numbers are stored only when somebody set them by hand or the row
--  was made with numbers of its own; otherwise they come from the
--  reason, so a change to the weights reaches every row that carries
--  it.  Rows are never deleted by the code: an event that used to lift
--  a decision marks the row resurrected instead.
with Ada.Strings.Unbounded;

with Stabbypossum_Remote_Policy;

package Stabbypossum_Remote_Policy_Rows is

   use Ada.Strings.Unbounded;

   type Row is record
      Target      : Unbounded_String;
      --  The flag's UUID (Stabbypossum_Policy_Reasons.Id for a built-in
      --  one); only a damaged row holds a name nothing knows.
      Reason      : Unbounded_String;
      --  "hand", or the event that made the row.
      Origin      : Unbounded_String;
      Has_Values  : Boolean := False;
      Values      : Stabbypossum_Remote_Policy.Limit;
      Resurrected : Boolean := False;
      Created     : Natural := 0;
      Changed     : Natural := 0;
      --  Set by hand with the flag: what the target left here is
      --  deleted and nothing of it is stored again.  Purged is when the
      --  deletion was done, 0 while it is still to do.
      Purge       : Boolean := False;
      Purged      : Natural := 0;
      --  Never stored: the numbers of a flag the administrator added,
      --  read with the row, so a change to the flag reaches the row.
      Has_Flag    : Boolean := False;
      Flag_Values : Stabbypossum_Remote_Policy.Limit;
   end record;

   function Instance_Table (Base : String) return String;
   function User_Table (Base, Uid : String) return String;

   --  Fills Has_Flag and Flag_Values when the reason is a flag the
   --  administrator added, and gives the row its UUID.  Base is the
   --  instance's folder.
   procedure Attach_Flag (Base : String; Item : in out Row);

   --  The UUID of the flag Text names: a UUID, a built-in name (new or
   --  old) or an added flag's name.  "" when nothing is known by it.
   --  Base is the instance's folder.
   function Resolve (Base, Text : String) return String;

   --  What a person reads for the flag Id: its name, or Id itself when
   --  no flag has it.  Base is the instance's folder.
   function Flag_Name (Base, Id : String) return String;

   --  How many rows, on the instance table and on every user's, carry
   --  the flag Id.  False when a table could not be read completely.
   --  Base is the instance's folder.
   function Uses (Base, Id : String; Count : out Natural) return Boolean;

   --  Once, at start: every row still naming its flag is written with
   --  the UUID.  A row whose name nothing knows stays as it is (logged
   --  at ERR when read).  Base is the instance's folder.
   function Migrate (Base : String) return Boolean;

   --  The numbers the row stands for.  On an instance a maximum of 0
   --  brings the longest wait with it.
   function Effective
     (Item : Row; Instance : Boolean) return Stabbypossum_Remote_Policy.Limit;

   --  False when there is no row for Target, or it cannot be read.
   function Find
     (Base, Table, Target : String; Item : out Row) return Boolean;

   --  Writes the row, replacing the one for the same target.
   function Save (Base, Table : String; Item : Row) return Boolean;

   --  Only for a person deleting a row from the web UI.
   function Remove (Base, Table, Target : String) return Boolean;

   --  False when the table could not be read completely.
   function Scan
     (Base, Table : String;
      Process     : not null access procedure (Item : Row)) return Boolean;

   function Period_Name (Per : Stabbypossum_Remote_Policy.Period) return String;
   function Parse_Period
     (Name : String; Per : out Stabbypossum_Remote_Policy.Period)
      return Boolean;

   --  Seconds since 1970, as the rows stamp Created and Changed.
   function Now_Seconds return Natural;

   --  Where the rows the code writes come from.  The automatic ones are
   --  the rows an event can resurrect; a row made by a person, or the
   --  unanswered follow, stays as it was made.
   Origin_Hand       : constant String := "hand";
   Origin_Client     : constant String := "client";
   Origin_Import     : constant String := "import";
   Origin_Conversion : constant String := "conversion";
   Origin_Automatic  : constant String := "automatic";
   Origin_Probe      : constant String := "probe";
   Origin_Unanswered_Follow : constant String := "unanswered-follow";
   --  Written by the protocol check as the administrator would write it:
   --  not automatic, so it stays until somebody removes it.
   Origin_Protocol_Check : constant String := "protocol-check";
   --  The events that write a block on a user's table, named as they
   --  happened: a refused delivery, a Block from them, a follow that
   --  failed.  These are the automatic ones, with Origin_Automatic and
   --  Origin_Probe.

   function Is_Automatic (Item : Row) return Boolean;

   --  A row with a maximum of 0.  A resurrected row never is.
   function Is_Block (Item : Row; Instance : Boolean) return Boolean;

   --  Found, and not resurrected.
   function Active
     (Base, Table, Target : String; Item : out Row) return Boolean;

   --  Writes a row for Target, unless one already stands that is as
   --  harsh: a row that is not resurrected is replaced only when the
   --  new one is a block and the old one is not.  True when the table
   --  holds a standing row for Target afterwards.  With Has_Values the
   --  numbers are the row's own, otherwise they come from Reason.
   function Put
     (Base, Table, Target : String;
      Reason     : String;
      Origin     : String;
      Instance   : Boolean;
      Has_Values : Boolean := False;
      Values     : Stabbypossum_Remote_Policy.Limit :=
        Stabbypossum_Remote_Policy.No_Penalty) return Boolean;

   --  The event that used to lift a decision: a standing automatic row
   --  for Target is marked resurrected.  True when nothing was left to
   --  do or the row was written.
   function Resurrect (Base, Table, Target : String) return Boolean;

end Stabbypossum_Remote_Policy_Rows;
