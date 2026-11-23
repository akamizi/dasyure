with Ada.Strings.Unbounded;
with System;
package Native_Unbounded_Copy is
   --  Copies Source into the Length (Source) bytes at Target, a slice at
   --  a time.  A response body is never copied whole onto the task's
   --  secondary stack: GNAT keeps the space of a task's largest use of
   --  it for the life of the task, and the HTTP tasks live as long as
   --  the process (16 parallel GETs of a 627 KB stylesheet kept 30 MiB).
   procedure Copy
     (Source : Ada.Strings.Unbounded.Unbounded_String;
      Target : System.Address);
end Native_Unbounded_Copy;
