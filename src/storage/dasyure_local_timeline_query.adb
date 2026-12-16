with Ada.Strings.Unbounded;

with Dasyure_JSON; use Dasyure_JSON;

with Dasyure_Log;

package body Dasyure_Local_Timeline_Query is
   use type Dasyure_Local_Delivery.Window_Status;

   Max_Window_Reads : constant Positive := 20_000;


   procedure Read_URIs
     (Target    : Dasyure_Local_Delivery.Delivery_Target;
      Max_Items : Positive;
      URIs      : out Dasyure_JSON.Value;
      Has_More  : out Boolean;
      Status    : out Query_Status)
   is
      Cursor : Dasyure_Local_Delivery.Timeline_Cursor :=
        Dasyure_Local_Delivery.First_Cursor (Target);
      Next_Cursor : Dasyure_Local_Delivery.Timeline_Cursor := Cursor;
      Items : Dasyure_JSON.Value;
      More : Boolean := False;
      ETag : Ada.Strings.Unbounded.Unbounded_String;
      Generation : Natural := 0;
      Window : Dasyure_Local_Delivery.Window_Status;
      Window_Reads : Natural := 0;
      Count : Natural := 0;

      procedure Log_Failure (Reason : String; Retry : Boolean) is
      begin
         Dasyure_Log.Error_XULF
           (Context => "local-delivery.query",
            Event   => "uri-read-failed",
            Reason  => Reason,
            File    => "src/storage/dasyure_local_timeline_query.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("status", Query_Status'Image (Status))
              & Dasyure_Log.Field ("max-items", Max_Items)
              & Dasyure_Log.Field ("items-read", Count)
              & Dasyure_Log.Field
                ("retry", (if Retry then "true" else "false")),
            Required_Fields => "status,max-items,items-read,retry");
      end Log_Failure;
   begin
      URIs := Dasyure_JSON.Create_Array;
      Has_More := False;
      if Max_Items > Max_Query_Items then
         Status := Query_Bound_Exceeded;
         Log_Failure ("caller-bound-exceeded", False);
         return;
      elsif not Dasyure_Local_Delivery.Is_Valid (Target) then
         Status := Query_Invalid_Target;
         Log_Failure ("invalid-target", False);
         return;
      end if;

      loop
         Window_Reads := Window_Reads + 1;
         if Window_Reads > Max_Window_Reads then
            Status := Query_Bound_Exceeded;
            Has_More := True;
            Log_Failure ("window-read-bound-exceeded", False);
            return;
         end if;

         Dasyure_Local_Delivery.Read_Window
           (Target      => Target,
            Cursor      => Cursor,
            Limit       =>
              Positive'Min
                (Dasyure_Local_Delivery.Max_Window_Items,
                 Max_Items - Count),
            Items       => Items,
            Next_Cursor => Next_Cursor,
            Has_More    => More,
            ETag        => ETag,
            Generation  => Generation,
            Status      => Window);

         case Window is
            when Dasyure_Local_Delivery.Window_Empty =>
               Status := (if Count = 0 then Query_Empty else Query_Read);
               Has_More := False;
               return;
            when Dasyure_Local_Delivery.Window_Read =>
               null;
            when Dasyure_Local_Delivery.Window_Invalid_Target
               | Dasyure_Local_Delivery.Window_Invalid_Cursor
               | Dasyure_Local_Delivery.Window_Invalid_Limit =>
               Status := Query_Invalid_Target;
               Log_Failure ("invalid-window-request", False);
               return;
            when Dasyure_Local_Delivery.Window_Corrupt =>
               Status := Query_Corrupt;
               Log_Failure ("materialized-timeline-corrupt", False);
               return;
            when Dasyure_Local_Delivery.Window_IO_Error =>
               Status := Query_IO_Error;
               Log_Failure ("materialized-timeline-io-error", True);
               return;
         end case;

         for Index in 1 .. Length (Items) loop
            declare
               Projection : constant Dasyure_JSON.Value := Get (Items, Index);
               URI : constant String := String_Field (Projection, "uri");
            begin
               if URI = "" then
                  Status := Query_Corrupt;
                  Log_Failure ("projection-uri-missing", False);
                  return;
               end if;
               Append (URIs, Create (URI));
               Count := Count + 1;
               exit when Count = Max_Items;
            end;
         end loop;

         if Count = Max_Items then
            Has_More := More;
            Status := Query_Read;
            return;
         elsif not More then
            Has_More := False;
            Status := (if Count = 0 then Query_Empty else Query_Read);
            return;
         end if;
         Cursor := Next_Cursor;
      end loop;
   exception
      when others =>
         URIs := Dasyure_JSON.Create_Array;
         Has_More := False;
         Status := Query_IO_Error;
         Dasyure_Log.Error_XULF
           (Context => "local-delivery.query",
            Event   => "uri-read-failed",
            Reason  => "exception",
            File    => "src/storage/dasyure_local_timeline_query.adb",
            Line    => 1,
            Extra   => Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "retry");
   end Read_URIs;

end Dasyure_Local_Timeline_Query;
