package body Stabbypossum_Mental_Health_Helpers
  with SPARK_Mode
is
   function Is_Authenticated (Viewer_UID : String) return Boolean is
   begin
      return Viewer_UID'Length > 0;
   end Is_Authenticated;

   function May_Enumerate_Contacts
     (Viewer_UID  : String;
      Account_UID : String) return Boolean
   is
   begin
      return Viewer_UID'Length > 0
        and then Account_UID'Length > 0
        and then Viewer_UID = Account_UID;
   end May_Enumerate_Contacts;

   function Visible_Contact_Count
     (Authenticated : Boolean;
      Real_Count    : Natural;
      Entropy       : Natural) return Natural
   is
   begin
      if Authenticated then
         return Real_Count;
      end if;

      return Synthetic_Contact_Count_Minimum
        + (Entropy mod Synthetic_Contact_Count_Span);
   end Visible_Contact_Count;

   function Post_Count_Baseline
     (Followers_Count : Natural;
      Following_Count : Natural) return Natural
   is
   begin
      if Followers_Count = 0 or else Following_Count = 0 then
         return 0;
      elsif Followers_Count > Natural'Last / 2 / Following_Count then
         return Natural'Last / 2;
      end if;

      return Followers_Count * Following_Count;
   end Post_Count_Baseline;

   function Visible_Post_Count
     (Authenticated   : Boolean;
      Real_Count      : Natural;
      Followers_Count : Natural;
      Following_Count : Natural;
      Entropy          : Natural) return Natural
   is
      Baseline : constant Natural :=
        Post_Count_Baseline (Followers_Count, Following_Count);
   begin
      if Authenticated then
         return Real_Count;
      elsif Baseline = 0 then
         return 0;
      end if;

      return Baseline + (Entropy mod (Baseline + 1));
   end Visible_Post_Count;

   function Synthetic_Join_Day_Offset
     (Entropy : Natural) return Natural
   is
   begin
      return Entropy mod First_World_War_Day_Count;
   end Synthetic_Join_Day_Offset;

   function Visible_Instance_User_Count
     (Authenticated : Boolean;
      Real_Count    : Natural;
      Entropy       : Natural) return Natural
   is
   begin
      if Authenticated then
         return Real_Count;
      end if;

      return Synthetic_Instance_User_Count_Minimum
        + (Entropy mod Synthetic_Instance_User_Count_Span);
   end Visible_Instance_User_Count;

   function Synthetic_Active_Month_Count
     (Users_Total : Synthetic_Instance_User_Count;
      Entropy     : Natural) return Natural
   is
      Span : constant Positive :=
        Synthetic_Active_Month_Permille_Maximum
          - Synthetic_Active_Month_Permille_Minimum + 1;
      Permille : constant Natural :=
        Synthetic_Active_Month_Permille_Minimum + (Entropy mod Span);
   begin
      return Users_Total * Permille / 1_000;
   end Synthetic_Active_Month_Count;

   function Synthetic_Active_Halfyear_Count
     (Users_Total : Synthetic_Instance_User_Count;
      Entropy     : Natural) return Natural
   is
      Span : constant Positive :=
        Synthetic_Active_Halfyear_Permille_Maximum
          - Synthetic_Active_Halfyear_Permille_Minimum + 1;
      Permille : constant Natural :=
        Synthetic_Active_Halfyear_Permille_Minimum + (Entropy mod Span);
   begin
      return Users_Total * Permille / 1_000;
   end Synthetic_Active_Halfyear_Count;

   function NodeInfo_Schedule_Offset
     (Instance_Key : String) return Natural
   is
      Result : Natural := 0;
   begin
      for Ch of Instance_Key loop
         Result :=
           (Result + Character'Pos (Ch))
             mod Synthetic_NodeInfo_Starting_Post_Span;
         pragma Loop_Invariant
           (Result < Synthetic_NodeInfo_Starting_Post_Span);
      end loop;

      return Result;
   end NodeInfo_Schedule_Offset;

   function Synthetic_NodeInfo_Starting_Posts
     (Schedule_Offset : Natural)
      return Synthetic_NodeInfo_Starting_Post_Count
   is
   begin
      return Synthetic_NodeInfo_Starting_Post_Minimum
        + (Schedule_Offset mod Synthetic_NodeInfo_Starting_Post_Span);
   end Synthetic_NodeInfo_Starting_Posts;

   function Synthetic_NodeInfo_Daily_Increment
     (Starting_Posts : Synthetic_NodeInfo_Starting_Post_Count) return Positive
   is
   begin
      return
        (Starting_Posts * Synthetic_NodeInfo_Daily_Growth_Percent + 99) / 100;
   end Synthetic_NodeInfo_Daily_Increment;

   function Synthetic_NodeInfo_Post_Total
     (Day_Number      : Synthetic_NodeInfo_Day_Number;
      Starting_Posts  : Synthetic_NodeInfo_Starting_Post_Count) return Natural
   is
   begin
      return
        Starting_Posts
          + Day_Number * Synthetic_NodeInfo_Daily_Increment (Starting_Posts);
   end Synthetic_NodeInfo_Post_Total;
end Stabbypossum_Mental_Health_Helpers;
