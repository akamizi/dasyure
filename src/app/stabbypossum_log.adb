with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Text_IO;

with Stabbypossum_Stats;
with Stabbypossum_XULF_Helpers;

package body Stabbypossum_Log is
   Debug_Mode : Boolean := False;

   protected Log_Output is
      procedure Put_Line (Line : String);
   end Log_Output;

   protected body Log_Output is
      procedure Put_Line (Line : String) is
      begin
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Line);
         Ada.Text_IO.Flush (Ada.Text_IO.Standard_Error);
      end Put_Line;
   end Log_Output;

   function Timestamp return String is
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   begin
      return Ada.Calendar.Formatting.Image
        (Date                  => Now,
         Include_Time_Fraction => True);
   end Timestamp;

   function Bounded (Value : String) return String is
      -- Kept small and deliberate: Bounded_Extra's fallback below
      -- replaces the *entire* combined Extra string with a single
      -- sentinel field once it exceeds 16_000 bytes, which silently
      -- wipes out every field name a caller declared Required --
      -- turning a caller's own missing-required-field safety net into
      -- a crash reachable by anyone who can make ONE logged value
      -- large (e.g. a request URI). With every individual field capped
      -- here, no realistic call site (this codebase's largest is under
      -- 20 fields) can push the combined total anywhere near that
      -- threshold, so the destructive fallback is no longer reachable
      -- through attacker-controlled input.
      Max_Field_Length : constant Natural := 512;
   begin
      if Value'Length <= Max_Field_Length then
         return Value;
      end if;

      return Value (Value'First .. Value'First + Max_Field_Length - 1);
   end Bounded;

   function Bounded_Extra (Extra : String) return String is
      Max_Extra_Length : constant Natural := 16_000;
   begin
      if Extra'Length <= Max_Extra_Length then
         return Extra;
      end if;

      return Stabbypossum_XULF_Helpers.Field ("extra_truncated", "true");
   end Bounded_Extra;

   procedure Put_JSON
     (Level   : String;
      Context : String;
      Info    : String;
      Reason  : String;
      Path    : String;
      Line    : Natural;
      Extra   : String := "")
   is
   begin
      Log_Output.Put_Line
        (Stabbypossum_XULF_Helpers.XULF_Line
           (Level     => Bounded (Level),
            Timestamp => Timestamp,
            Context   => Bounded (Context),
            Info      => Bounded (Info),
            Reason    => Bounded (Reason),
            Path      => Bounded (Path),
            Line      => Line,
            Extra     => Bounded_Extra (Extra)));
   end Put_JSON;

   procedure Put (Level, Message : String) is
   begin
      Put_JSON
        (Level   => Level,
         Context => "legacy",
         Info    => Message,
         Reason  => "",
         Path    => "",
         Line    => 0);
   end Put;

   procedure Panic_Debug_XULF
     (Problem         : String;
      Context         : String;
      Event           : String;
      Reason          : String;
      File            : String;
      Line            : Natural;
      Site            : String;
      Extra           : String;
      Required_Fields : String) is
   begin
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "XULF-PANIC problem="
         & Problem
         & " context="
         & Bounded (Context)
         & " event="
         & Bounded (Event)
         & " reason="
         & Bounded (Reason)
         & " file="
         & Bounded (File)
         & " line="
         & Natural'Image (Line)
         & " site="
         & Bounded (Site)
         & " required="
         & Bounded (Required_Fields)
         & " extra="
         & Bounded_Extra (Extra));
      Ada.Text_IO.Flush (Ada.Text_IO.Standard_Error);
   end Panic_Debug_XULF;

   function Debug_Enabled return Boolean is (Debug_Mode);

   procedure Initialize (Debug_Enabled : Boolean) is
   begin
      Debug_Mode := Debug_Enabled;
      if Debug_Mode then
         Put ("info", "debug logging enabled");
      end if;
   end Initialize;

   procedure Debug (Message : String) is
   begin
      if Debug_Mode then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "XULF-PANIC problem=legacy-debug context=legacy event=debug"
            & " reason=legacy-debug-forbidden required=n/a extra="
            & Bounded (Message));
         Ada.Text_IO.Flush (Ada.Text_IO.Standard_Error);
      end if;
   end Debug;

   procedure Info (Message : String) is
   begin
      Put ("info", Message);
   end Info;

   procedure Error (Message : String) is
   begin
      Put ("error", Message);
   end Error;

   function Field (Name, Value : String) return String is
   begin
      return Stabbypossum_XULF_Helpers.Field (Bounded (Name), Bounded (Value));
   end Field;

   function Field (Name : String; Value : Integer) return String is
   begin
      return Stabbypossum_XULF_Helpers.Field (Bounded (Name), Value);
   end Field;

   function Masked (Value : String) return String is
   begin
      return Stabbypossum_XULF_Helpers.Masked (Bounded (Value));
   end Masked;

   procedure Debug_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String;
      Extra   : String := "";
      Required_Fields : String := "") is
      Site_Extra : constant String :=
        Stabbypossum_XULF_Helpers.Field ("site", Bounded (Site))
        & Extra;
      Site_Required : constant String :=
        (if Required_Fields = "" then "site" else Required_Fields & ",site");
   begin
      if Debug_Mode then
         if Reason = "" then
            Panic_Debug_XULF
              (Problem         => "missing-reason",
               Context         => Context,
               Event           => Event,
               Reason          => Reason,
               File            => File,
               Line            => Line,
               Site            => Site,
               Extra           => Site_Extra,
               Required_Fields => Site_Required);
            return;
         end if;

         if File = "" or else Line = 0 then
            Panic_Debug_XULF
              (Problem         => "missing-source-location",
               Context         => Context,
               Event           => Event,
               Reason          => Reason,
               File            => File,
               Line            => Line,
               Site            => Site,
               Extra           => Site_Extra,
               Required_Fields => Site_Required);
            return;
         end if;

         if Site = "" then
            Panic_Debug_XULF
              (Problem         => "missing-site",
               Context         => Context,
               Event           => Event,
               Reason          => Reason,
               File            => File,
               Line            => Line,
               Site            => Site,
               Extra           => Site_Extra,
               Required_Fields => Site_Required);
            return;
         end if;

         if Required_Fields = ""
           or else not Stabbypossum_XULF_Helpers.Has_All_Fields
             (Bounded_Extra (Site_Extra), Bounded_Extra (Site_Required))
         then
            Panic_Debug_XULF
              (Problem         => "missing-required-field",
               Context         => Context,
               Event           => Event,
               Reason          => Reason,
               File            => File,
               Line            => Line,
               Site            => Site,
               Extra           => Site_Extra,
               Required_Fields => Site_Required);
            return;
         end if;

         Put_JSON
           (Level   => "debug",
            Context => Context,
            Info    => Event,
            Reason  => Reason,
            Path    => File,
            Line    => Line,
            Extra   => Site_Extra);
      end if;
   end Debug_XULF;

   procedure Info_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String := "";
      Extra   : String := "";
      Required_Fields : String := "") is
      Site_Extra : constant String :=
        (if Site = ""
         then Extra
         else Stabbypossum_XULF_Helpers.Field ("site", Bounded (Site)) & Extra);
      Site_Required : constant String :=
        (if Site = "" then Required_Fields
         elsif Required_Fields = "" then "site"
         else Required_Fields & ",site");
   begin
      if Site_Required /= ""
        and then not Stabbypossum_XULF_Helpers.Has_All_Fields
          (Bounded_Extra (Site_Extra), Bounded_Extra (Site_Required))
      then
         Panic_Debug_XULF
           (Problem         => "missing-required-field",
            Context         => Context,
            Event           => Event,
            Reason          => Reason,
            File            => File,
            Line            => Line,
            Site            => Site,
            Extra           => Site_Extra,
            Required_Fields => Site_Required);
         return;
      end if;

      Stabbypossum_Stats.Count_Event ("info", Context, Event, Reason);
      Put_JSON
        (Level   => "info",
         Context => Context,
         Info    => Event,
         Reason  => Reason,
         Path    => File,
         Line    => Line,
         Extra   => Site_Extra);
   end Info_XULF;

   procedure Warn_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String := "";
      Extra   : String := "";
      Required_Fields : String := "") is
      Site_Extra : constant String :=
        (if Site = ""
         then Extra
         else Stabbypossum_XULF_Helpers.Field ("site", Bounded (Site)) & Extra);
      Site_Required : constant String :=
        (if Site = "" then Required_Fields
         elsif Required_Fields = "" then "site"
         else Required_Fields & ",site");
   begin
      if Site_Required /= ""
        and then not Stabbypossum_XULF_Helpers.Has_All_Fields
          (Bounded_Extra (Site_Extra), Bounded_Extra (Site_Required))
      then
         Panic_Debug_XULF
           (Problem         => "missing-required-field",
            Context         => Context,
            Event           => Event,
            Reason          => Reason,
            File            => File,
            Line            => Line,
            Site            => Site,
            Extra           => Site_Extra,
            Required_Fields => Site_Required);
         return;
      end if;

      Stabbypossum_Stats.Count_Event ("warn", Context, Event, Reason);
      Put_JSON
        (Level   => "warn",
         Context => Context,
         Info    => Event,
         Reason  => Reason,
         Path    => File,
         Line    => Line,
         Extra   => Site_Extra);
   end Warn_XULF;

   procedure Error_XULF
     (Context : String;
      Event   : String;
      Reason  : String;
      File    : String;
      Line    : Natural;
      Site    : String := "";
      Extra   : String := "";
      Required_Fields : String := "") is
      Site_Extra : constant String :=
        (if Site = ""
         then Extra
         else Stabbypossum_XULF_Helpers.Field ("site", Bounded (Site)) & Extra);
      Site_Required : constant String :=
        (if Site = "" then Required_Fields
         elsif Required_Fields = "" then "site"
         else Required_Fields & ",site");
   begin
      if Site_Required /= ""
        and then not Stabbypossum_XULF_Helpers.Has_All_Fields
          (Bounded_Extra (Site_Extra), Bounded_Extra (Site_Required))
      then
         Panic_Debug_XULF
           (Problem         => "missing-required-field",
            Context         => Context,
            Event           => Event,
            Reason          => Reason,
            File            => File,
            Line            => Line,
            Site            => Site,
            Extra           => Site_Extra,
            Required_Fields => Site_Required);
         return;
      end if;

      Stabbypossum_Stats.Count_Event ("error", Context, Event, Reason);
      Put_JSON
        (Level   => "error",
         Context => Context,
         Info    => Event,
         Reason  => Reason,
         Path    => File,
         Line    => Line,
         Extra   => Site_Extra);
   end Error_XULF;
end Stabbypossum_Log;
