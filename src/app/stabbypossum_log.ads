package Stabbypossum_Log is
   procedure Initialize (Debug_Enabled : Boolean);
   --  For a debug line whose fields cost something to build (lists of
   --  every recipient): Ada builds the arguments before Debug_XULF can
   --  drop the line.
   function Debug_Enabled return Boolean;

   procedure Debug (Message : String);
   procedure Info (Message : String);
   procedure Error (Message : String);

   function Field (Name, Value : String) return String;
   function Field (Name : String; Value : Integer) return String;
   function Masked (Value : String) return String;

   procedure Debug_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String;
      Extra   : String := "";
      Required_Fields : String := "")
   with Pre => Reason'Length > 0;

   procedure Info_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String := "";
      Extra   : String := "";
      Required_Fields : String := "")
   with Pre => Reason'Length > 0;

   procedure Warn_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String := "";
      Extra   : String := "";
      Required_Fields : String := "")
   with Pre => Reason'Length > 0;

   procedure Error_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String := "";
      Extra   : String := "";
      Required_Fields : String := "")
   with Pre => Reason'Length > 0;
end Stabbypossum_Log;
