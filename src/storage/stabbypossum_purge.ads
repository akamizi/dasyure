with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Stabbypossum_Server_Config;

--  A row with Purge ticked clears this server of what it names and
--  keeps it out: on an account, that account's posts, whoever here wrote
--  the row; on an instance, every account there.  Without it a row
--  refuses or holds back, and leaves what is stored as it is.
package Stabbypossum_Purge is

   --  Author is an actor or object URL.  True when such a row stands on
   --  its instance, or on it in any local user's table.
   function Covers
     (Config : Stabbypossum_Server_Config.Server_Config;
      Author : String) return Boolean;

   --  One row with Purge: an account by its address, an instance by its
   --  host, and whose table it is in ("" for the instance's).
   type Target is record
      Instance : Boolean := False;
      Name     : Ada.Strings.Unbounded.Unbounded_String;
      UID      : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   package Target_Vectors is new Ada.Containers.Vectors (Positive, Target);

   --  The rows with Purge; Pending_Only keeps those not purged yet, and
   --  Admin_Only those of the instance's table and the admin's.  A table
   --  that cannot be read is logged at ERR and left out.
   function Targets
     (Config       : Stabbypossum_Server_Config.Server_Config;
      Pending_Only : Boolean;
      Admin_Only   : Boolean := False) return Target_Vectors.Vector;

   --  Author is Item's account, or on Item's instance.
   function Covers (Item : Target; Author : String) return Boolean;

   --  Text a file must hold to be about Item, before it is parsed.
   function Needle (Item : Target) return String;

end Stabbypossum_Purge;
