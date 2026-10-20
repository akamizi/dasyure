with Ada.Strings.Unbounded;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Log;

package body Stabbypossum_Local_Timeline_Query is
   use type Stabbypossum_Local_Delivery.Window_Status;

   Max_Window_Reads : constant Positive := 20_000;


   procedure Read_URIs
     (Target    : Stabbypossum_Local_Delivery.Delivery_Target;
      Max_Items : Positive;
      URIs      : out Stabbypossum_JSON.Value;
      Has_More  : out Boolean;
      Status    : out Query_Status)
   is
      Cursor : Stabbypossum_Local_Delivery.Timeline_Cursor :=
        Stabbypossum_Local_Delivery.First_Cursor (Target);
      Next_Cursor : Stabbypossum_Local_Delivery.Timeline_Cursor := Cursor;
      Items : Stabbypossum_JSON.Value;
      More : Boolean := False;
      ETag : Ada.Strings.Unbounded.Unbounded_String;
      Generation : Natural := 0;
      Window : Stabbypossum_Local_Delivery.Window_Status;
      Window_Reads : Natural := 0;
      Count : Natural := 0;

      procedure Log_Failure (Reason : String; Retry : Boolean) is
      begin
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.query",
            Event   => "uri-read-failed",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_local_timeline_query.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("status", Query_Status'Image (Status))
              & Stabbypossum_Log.Field ("max-items", Max_Items)
              & Stabbypossum_Log.Field ("items-read", Count)
              & Stabbypossum_Log.Field
                ("retry", (if Retry then "true" else "false")),
            Required_Fields => "status,max-items,items-read,retry");
      end Log_Failure;
   begin
      URIs := Stabbypossum_JSON.Create_Array;
      Has_More := False;
      if Max_Items > Max_Query_Items then
         Status := Query_Bound_Exceeded;
         Log_Failure ("caller-bound-exceeded", False);
         return;
      elsif not Stabbypossum_Local_Delivery.Is_Valid (Target) then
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

         Stabbypossum_Local_Delivery.Read_Window
           (Target      => Target,
            Cursor      => Cursor,
            Limit       =>
              Positive'Min
                (Stabbypossum_Local_Delivery.Max_Window_Items,
                 Max_Items - Count),
            Items       => Items,
            Next_Cursor => Next_Cursor,
            Has_More    => More,
            ETag        => ETag,
            Generation  => Generation,
            Status      => Window);

         case Window is
            when Stabbypossum_Local_Delivery.Window_Empty =>
               Status := (if Count = 0 then Query_Empty else Query_Read);
               Has_More := False;
               return;
            when Stabbypossum_Local_Delivery.Window_Read =>
               null;
            when Stabbypossum_Local_Delivery.Window_Invalid_Target
               | Stabbypossum_Local_Delivery.Window_Invalid_Cursor
               | Stabbypossum_Local_Delivery.Window_Invalid_Limit =>
               Status := Query_Invalid_Target;
               Log_Failure ("invalid-window-request", False);
               return;
            when Stabbypossum_Local_Delivery.Window_Corrupt =>
               Status := Query_Corrupt;
               Log_Failure ("materialized-timeline-corrupt", False);
               return;
            when Stabbypossum_Local_Delivery.Window_IO_Error =>
               Status := Query_IO_Error;
               Log_Failure ("materialized-timeline-io-error", True);
               return;
         end case;

         for Index in 1 .. Length (Items) loop
            declare
               Projection : constant Stabbypossum_JSON.Value := Get (Items, Index);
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
         URIs := Stabbypossum_JSON.Create_Array;
         Has_More := False;
         Status := Query_IO_Error;
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.query",
            Event   => "uri-read-failed",
            Reason  => "exception",
            File    => "src/storage/stabbypossum_local_timeline_query.adb",
            Line    => 1,
            Extra   => Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "retry");
   end Read_URIs;

end Stabbypossum_Local_Timeline_Query;
