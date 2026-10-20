with Ada.Calendar;
with Ada.Calendar.Formatting;

with Stabbypossum_Mental_Health_Helpers;
with Stabbypossum_Unpredictable_Token;

package body Stabbypossum_Mental_Health is
   use type Ada.Calendar.Time;

   function Random_Entropy return Natural is
      Hex : constant String :=
        Stabbypossum_Unpredictable_Token.Random_Hex (4);
   begin
      return Natural'Value ("16#" & Hex & "#");
   end Random_Entropy;

   function Is_Authenticated (Viewer_UID : String) return Boolean is
   begin
      return Stabbypossum_Mental_Health_Helpers.Is_Authenticated (Viewer_UID);
   end Is_Authenticated;

   function May_Enumerate_Contacts
     (Viewer_UID  : String;
      Account_UID : String) return Boolean
   is
   begin
      return Stabbypossum_Mental_Health_Helpers.May_Enumerate_Contacts
        (Viewer_UID, Account_UID);
   end May_Enumerate_Contacts;

   function Visible_Contact_Count
     (Viewer_UID : String;
      Real_Count : Natural) return Natural
   is
   begin
      if Is_Authenticated (Viewer_UID) then
         return Real_Count;
      end if;

      return Stabbypossum_Mental_Health_Helpers.Visible_Contact_Count
        (Authenticated => False,
         Real_Count    => Real_Count,
         Entropy       => Random_Entropy);
   end Visible_Contact_Count;

   function Visible_Post_Count
     (Viewer_UID      : String;
      Real_Count      : Natural;
      Followers_Count : Natural;
      Following_Count : Natural) return Natural
   is
   begin
      if Is_Authenticated (Viewer_UID) then
         return Real_Count;
      end if;

      return Stabbypossum_Mental_Health_Helpers.Visible_Post_Count
        (Authenticated   => False,
         Real_Count      => Real_Count,
         Followers_Count => Followers_Count,
         Following_Count => Following_Count,
         Entropy          => Random_Entropy);
   end Visible_Post_Count;

   function Visible_Join_Date
     (Viewer_UID : String;
      Real_Date  : String) return String
   is
   begin
      if Is_Authenticated (Viewer_UID) then
         return Real_Date;
      end if;

      declare
         First_Day : constant Ada.Calendar.Time :=
           Ada.Calendar.Formatting.Time_Of
             (Year    => 1914,
              Month   => 7,
              Day     => 28,
              Seconds => 0.0,
              Time_Zone => 0);
         Offset : constant Natural :=
           Stabbypossum_Mental_Health_Helpers.Synthetic_Join_Day_Offset
             (Random_Entropy);
         Synthetic_Date : constant Ada.Calendar.Time :=
           First_Day + Duration (Offset) * 86_400.0;
         Image : constant String :=
           Ada.Calendar.Formatting.Image
             (Date                  => Synthetic_Date,
              Include_Time_Fraction => False,
              Time_Zone             => 0);
      begin
         return Image (Image'First .. Image'First + 9) & "T00:00:00Z";
      end;
   end Visible_Join_Date;

   function Visible_Instance_User_Count
     (Viewer_UID : String;
      Real_Count : Natural) return Natural
   is
   begin
      if Is_Authenticated (Viewer_UID) then
         return Real_Count;
      end if;

      return Stabbypossum_Mental_Health_Helpers.Visible_Instance_User_Count
        (Authenticated => False,
         Real_Count    => Real_Count,
         Entropy       => Random_Entropy);
   end Visible_Instance_User_Count;

   function Visible_NodeInfo_User_Metrics
     (Viewer_UID           : String;
      Real_Total           : Natural;
      Real_Active_Month    : Natural;
      Real_Active_Halfyear : Natural) return NodeInfo_User_Metrics
   is
   begin
      if Is_Authenticated (Viewer_UID) then
         return
           (Total           => Real_Total,
            Active_Month    => Real_Active_Month,
            Active_Halfyear => Real_Active_Halfyear);
      end if;

      declare
         Total : constant
           Stabbypossum_Mental_Health_Helpers.Synthetic_Instance_User_Count :=
             Stabbypossum_Mental_Health_Helpers.Synthetic_Instance_User_Count
               (Visible_Instance_User_Count
                  (Viewer_UID => "", Real_Count => Real_Total));
      begin
         return
           (Total => Total,
            Active_Month =>
              Stabbypossum_Mental_Health_Helpers.Synthetic_Active_Month_Count
                (Total, Random_Entropy),
            Active_Halfyear =>
              Stabbypossum_Mental_Health_Helpers.Synthetic_Active_Halfyear_Count
                (Total, Random_Entropy));
      end;
   end Visible_NodeInfo_User_Metrics;

   function Current_NodeInfo_Day_Number
     return Stabbypossum_Mental_Health_Helpers.Synthetic_NodeInfo_Day_Number
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (Year => 2026, Month => 8, Day => 25);
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Raw_Days : Natural;
   begin
      if Now <= Epoch then
         return 0;
      end if;

      Raw_Days :=
        Natural
          (Long_Float'Floor
             (Long_Float (Now - Epoch) / 86_400.0));
      return
        (if Raw_Days >
             Stabbypossum_Mental_Health_Helpers.Synthetic_NodeInfo_Max_Day
         then Stabbypossum_Mental_Health_Helpers.Synthetic_NodeInfo_Max_Day
         else Raw_Days);
   end Current_NodeInfo_Day_Number;

   function Visible_NodeInfo_Post_Metrics
     (Viewer_UID   : String;
      Real_Count   : Natural;
      Instance_Key : String) return NodeInfo_Post_Metrics
   is
   begin
      if Is_Authenticated (Viewer_UID) then
         return (Total_Count => Real_Count, Daily_Count => 0);
      end if;

      declare
         Day_Number : constant
           Stabbypossum_Mental_Health_Helpers.Synthetic_NodeInfo_Day_Number :=
             Current_NodeInfo_Day_Number;
         Schedule_Offset : constant Natural :=
           Stabbypossum_Mental_Health_Helpers.NodeInfo_Schedule_Offset
             (Instance_Key);
         Starting_Posts : constant
           Stabbypossum_Mental_Health_Helpers.
             Synthetic_NodeInfo_Starting_Post_Count :=
               Stabbypossum_Mental_Health_Helpers.
                 Synthetic_NodeInfo_Starting_Posts (Schedule_Offset);
      begin
         return
           (Total_Count =>
              Stabbypossum_Mental_Health_Helpers.Synthetic_NodeInfo_Post_Total
                (Day_Number, Starting_Posts),
            Daily_Count =>
              Stabbypossum_Mental_Health_Helpers.
                Synthetic_NodeInfo_Daily_Increment (Starting_Posts));
      end;
   end Visible_NodeInfo_Post_Metrics;

end Stabbypossum_Mental_Health;
