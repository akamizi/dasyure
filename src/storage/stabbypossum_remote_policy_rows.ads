--  The rows of the remote policy table, one file each.
--
--    policy/<md5 host>.json                  the admin's rows on instances
--    user/<uid>/policy/<md5 actor>.json      a user's rows on remote users
--
--  A row names its target (a host, or an actor URL, as the caller
--  normalized it), the reason, and where it came from.  A user row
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
      Reason      : Unbounded_String;
      --  "hand", or the event that made the row.
      Origin      : Unbounded_String;
      Has_Values  : Boolean := False;
      Values      : Stabbypossum_Remote_Policy.Limit;
      Resurrected : Boolean := False;
      Created     : Natural := 0;
      Changed     : Natural := 0;
   end record;

   function Instance_Table (Base : String) return String;
   function User_Table (Base, Uid : String) return String;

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

end Stabbypossum_Remote_Policy_Rows;
